# frozen_string_literal: true

module NotifyFcm
  # Decides whether and how long to wait before retrying (NF-53). +random+ returns a Float in [0, 1).
  class RetryPolicy
    RETRY_STATUSES = [429, 500, 502, 503, 504].freeze
    DEFAULT_RANDOM = lambda { rand }

    def initialize(max_retries, base_delay, max_delay, random = DEFAULT_RANDOM)
      @max_retries = max_retries
      @base_delay = base_delay
      @max_delay = max_delay
      @random = random
    end

    # Seconds to wait before retrying after a transport failure, or nil when retries are used up.
    def error_delay(attempt)
      backoff(attempt) if attempt < @max_retries
    end

    # Seconds to wait before retrying +result+, or nil when it must be returned to the caller instead:
    # not a retryable status, out of retries, QUOTA_EXCEEDED, or a Retry-After longer than max_retry_delay.
    def result_delay(attempt, result)
      return nil unless attempt < @max_retries && RETRY_STATUSES.include?(result.status)
      return nil if result.error_code == 'QUOTA_EXCEEDED'
      after = result.retry_after
      return nil if after && after > @max_delay
      [backoff(attempt), after.to_f].max
    end

    private

    def backoff(attempt)
      [@max_delay, @base_delay * 2**attempt].min * (0.5 + @random.call * 0.5)
    end
  end

  # Sends messages through the FCM HTTP v1 API. Thread-safe.
  class Client
    # The connection and access token of one request sequence. A plain class: its inspect shows no token.
    class Session
      attr_accessor :connection, :token

      def initialize(connection, token)
        @connection = connection
        @token = token
      end

      def inspect
        "#<#{self.class} connection=#{@connection.inspect}>"
      end
    end

    # What the workers of one batch share; its inspect shows no access token.
    class Job
      attr_reader :tokens, :message, :field, :access_token

      def initialize(tokens, message, field, access_token)
        @tokens = tokens
        @message = message
        @field = field
        @access_token = access_token
      end

      def inspect
        "#<#{self.class} tokens=#{@tokens.size} field=#{@field}>"
      end
    end

    PROJECT_ID = /\A[a-z0-9.:-]+\z/
    FIELDS = %w[token fid].freeze
    STOPPED_REFRESH = 'FCM rejected the access token while the batch was being stopped'

    # State shared by the workers of one deliver_all call (and, with size 0, the pause of a single deliver).
    class BatchRun
      attr_reader :results, :error

      def initialize(size)
        @results = Array.new(size)
        @error = nil
        @fatal = nil
        @halted = false
        @lock = Mutex.new
        @wake = ConditionVariable.new
      end

      def record(index, result)
        @lock.synchronize { @results[index] = result }
      end

      # Keeps the first failure (later ones are consequences of it) and halts the run.
      def stop(error)
        @lock.synchronize do
          @error ||= error
          @halted = true
          @wake.broadcast
        end
      end

      # Halts the run without a failure: nothing new starts and waiting workers wake at once.
      def halt
        @lock.synchronize do
          @halted = true
          @wake.broadcast
        end
      end

      # The first exception that is not a StandardError (NotImplementedError, SystemExit, ...) from a worker.
      def fatal
        @lock.synchronize { @fatal }
      end

      def fail_hard(exception)
        @lock.synchronize do
          @fatal ||= exception
          @halted = true
          @wake.broadcast
        end
      end

      def stopped?
        @lock.synchronize { @halted }
      end

      # Waits up to +seconds+; true when the run was halted meanwhile (the wait ends early).
      def pause(seconds)
        deadline = Time.now + seconds
        @lock.synchronize do
          remaining = seconds
          until @halted || remaining <= 0
            @wake.wait(@lock, remaining)
            remaining = deadline - Time.now
          end
          @halted
        end
      end

      # Runs the block, storing a +kind+ exception as the run's failure; returns the block's value or nil.
      def capture(kind = StandardError)
        yield
      rescue kind => e
        stop(e)
        nil
      end
    end

    attr_reader :project_id

    def initialize(credentials: nil, project_id: nil, token_provider: nil, token_uri: nil, validate_only: false,
                   concurrency: 32, open_timeout: 5, read_timeout: 15, write_timeout: 15, max_retries: 4,
                   retry_base_delay: 1.0, max_retry_delay: 30, ca_file: nil, ca_path: nil, proxy: nil,
                   endpoint: FCM_ENDPOINT)
      require_number(:concurrency, concurrency, Integer, 1)
      require_number(:max_retries, max_retries, Integer, 0)
      [[:open_timeout, open_timeout], [:read_timeout, read_timeout], [:write_timeout, write_timeout]].each do |pair|
        require_number(pair[0], pair[1], Numeric, 0, true)
      end
      require_number(:retry_base_delay, retry_base_delay, Numeric, 0)
      require_number(:max_retry_delay, max_retry_delay, Numeric, 0)
      Connection.parse(endpoint)
      Connection.parse(token_uri) unless token_uri.nil?
      store = Connection.build_store(ca_file, ca_path)
      proxy_arguments = Connection.proxy_arguments(proxy)

      @endpoint = endpoint
      @validate_only = !!validate_only
      @concurrency = concurrency
      @policy = RetryPolicy.new(max_retries, retry_base_delay, max_retry_delay)
      @connection_options = { cert_store: store, proxy: proxy_arguments, open_timeout: open_timeout,
                              read_timeout: read_timeout, write_timeout: write_timeout }
      @pool = ConnectionPool.new(concurrency, Connection::IDLE_SECONDS,
                                 lambda { Connection.new(@endpoint, @connection_options) })
      @provider, @project_id = build_provider(credentials, project_id, token_provider, token_uri)
      validate_project_id
      @path = "/v1/projects/#{@project_id}/messages:send"
    end

    # The service account's e-mail, or nil with a custom token_provider.
    def client_email
      @provider.client_email
    end

    # Sends one message; +message+ needs exactly one of token, fid, topic or condition.
    # Returns a Result for every FCM response; raises AuthenticationError or TransportError. The connection is kept for
    # the next call unless the request failed or the response said "Connection: close" (NF-55).
    def deliver(message)
      prepared = Message.new(message).single!
      type, target = prepared.target
      access_token = @provider.access_token # before a connection is taken: a token failure must not close a healthy one
      connection = @pool.take
      reusable = false
      begin
        session = Session.new(connection, access_token)
        result = send_message(session, prepared.envelope(@validate_only), type, target, BatchRun.new(0))
        reusable = connection.reusable?
        result
      ensure
        reusable ? @pool.give(connection) : connection.close
      end
    end

    # Sends +message+ (without a target) to every entry of +tokens+ using up to +concurrency+ threads. +target+ is the
    # message field the entries are sent in: 'token' (default) or 'fid'.
    def deliver_all(tokens, message, target = 'token')
      field = check_field(target)
      list = check_tokens(tokens)
      prepared = Message.new(message).batch!
      return BatchResult.new(list, [], nil) if list.empty?
      run = BatchRun.new(list.size)
      access_token = run.capture(NotifyFcm::Error) { @provider.access_token }
      launch(Job.new(list, prepared, field, access_token), run) unless run.stopped?
      BatchResult.new(list, run.results, run.error)
    end

    # Closes the idle connections of #deliver; the client stays usable.
    def close
      @pool.flush
    end

    def inspect
      "#<#{self.class} project_id=#{@project_id} #{@provider.label}>"
    end

    private

    def require_number(name, value, type, minimum, strict = false)
      valid = value.is_a?(type) && (strict ? value > minimum : value >= minimum)
      return if valid
      raise ArgumentError, "#{name} must be #{type == Integer ? 'an Integer' : 'a number'} " \
                           "#{strict ? '>' : '>='} #{minimum}"
    end

    def build_provider(credentials, project_id, token_provider, token_uri)
      if token_provider.nil?
        account = Credentials.load(credentials, token_uri)
        [TokenProvider::ServiceAccount.new(account, @connection_options), project_id || account.project_id]
      else
        raise ConfigurationError, 'credentials and token_provider are mutually exclusive' unless credentials.nil?
        raise ConfigurationError, 'token_provider must respond to call' unless token_provider.respond_to?(:call)
        raise ConfigurationError, 'project_id is required with token_provider' if project_id.nil?
        [TokenProvider::Callable.new(token_provider), project_id]
      end
    end

    def validate_project_id
      valid = @project_id.is_a?(String) && @project_id =~ PROJECT_ID
      raise ConfigurationError, 'project_id is missing or invalid' unless valid
    end

    def check_field(target)
      field = target.is_a?(Symbol) ? target.to_s : target
      raise ArgumentError, "target must be 'token' or 'fid'" unless FIELDS.include?(field)
      field
    end

    # Non-empty Strings that are valid UTF-8 after the same normalisation as message text; a bad token raises before
    # anything is sent, so one bad token never stops a batch halfway.
    def check_tokens(tokens)
      list = tokens.is_a?(Array) ? tokens.map { |token| token.is_a?(String) && !token.empty? ? Message.normalize_text(token) : nil } : [nil]
      raise ArgumentError, 'tokens must be an Array of non-empty, valid UTF-8 Strings' unless list.all?
      list
    end

    # The run is halted and every worker joined in the ensure, so an interrupted caller (Timeout, Thread#raise)
    # leaves no thread sending in the background.
    def launch(job, run)
      queue = Queue.new
      job.tokens.each_index { |index| queue << index }
      workers = []
      finished = false
      begin
        [@concurrency, job.tokens.size].min.times do
          workers << Thread.new { guarded_work(queue, job, run) }
        end
        workers.each(&:join)
        finished = true
      ensure
        run.halt
        # A caller that is interrupted (Timeout, Thread#raise, Thread#kill) must not wait for requests in flight, so the
        # workers are killed; each one closes its own connection while it unwinds.
        workers.each(&:kill) unless finished
        workers.each(&:join)
      end
      raise run.fatal unless run.fatal.nil?
    end

    # A worker must never die with an exception that join would re-raise while the others keep running: anything
    # that is not a StandardError is parked and re-raised in the calling thread once every worker has exited.
    def guarded_work(queue, job, run)
      run.capture { work(queue, job, run) }
    rescue Exception => e
      run.fail_hard(e)
    end

    def work(queue, job, run)
      connection = Connection.new(@endpoint, @connection_options)
      begin
        session = Session.new(connection, job.access_token)
        until run.stopped?
          index = next_index(queue)
          break if index.nil?
          token = job.tokens[index]
          result = send_message(session, job.message.envelope(@validate_only, token, job.field), job.field, token, run)
          run.record(index, result)
          run.stop(request_error(result, session.token)) if request_level_failure?(result)
        end
      ensure
        connection.close
      end
    end

    def next_index(queue)
      queue.pop(true)
    rescue ThreadError
      nil
    end

    # A failure that will hit every remaining token too, so the batch stops instead of repeating it.
    def request_level_failure?(result)
      result.retryable? || (result.error_code == 'INVALID_ARGUMENT' && !result.invalid_token?)
    end

    def request_error(result, access_token)
      text = NotifyFcm.filter_secrets("#{result.error_code} (HTTP #{result.status}) #{result.error_message}".strip, [access_token])
      RequestError.new("FCM request failed: #{text}", result)
    end

    # POST with the retry and token-refresh rules of NF-53 and NF-54.
    def send_message(session, body, type, target, run)
      attempt = 0
      refreshed = false
      loop do
        begin
          result = post(session, body, type, target)
        rescue TransportError
          @pool.flush
          delay = @policy.error_delay(attempt)
          raise if delay.nil? || run.pause(delay)
          attempt += 1
          next
        end
        if result.unauthenticated?
          # A stopped batch must not refresh the token or send again; the token stays pending.
          raise AuthenticationError, STOPPED_REFRESH if run.stopped?
          raise AuthenticationError, 'FCM rejected the access token again after a refresh' if refreshed
          refreshed = true
          @provider.invalidate(session.token)
          session.token = @provider.access_token
          raise AuthenticationError, STOPPED_REFRESH if run.stopped?
          next
        end
        if result.permission_denied?
          text = NotifyFcm.filter_secrets(result.error_message.to_s, [session.token])
          raise AuthenticationError, "FCM permission denied: #{text}"
        end
        delay = @policy.result_delay(attempt, result)
        return result if delay.nil? || run.pause(delay)
        attempt += 1
      end
    end

    def post(session, body, type, target)
      headers = { 'Authorization' => "Bearer #{session.token}", 'Content-Type' => 'application/json; charset=UTF-8' }
      response = session.connection.post(@path, headers, body)
      Result.new(response.status, response.body, response.headers, type, target, [session.token])
    rescue TransportError => e
      # FCM answered 200 and only the rest of the response was lost: the message was accepted, so it is never retried.
      raise unless e.status == 200
      Result.new(200, '', {}, type, target)
    end
  end
end
