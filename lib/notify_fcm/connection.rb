# frozen_string_literal: true

module NotifyFcm
  # One HTTPS connection (Net::HTTP, keep-alive) to a single https base URL. Not thread-safe: one per thread.
  class Connection
    MAX_BODY_BYTES = 1024 * 1024
    USER_AGENT = "notify_fcm/#{VERSION}"
    Response = Struct.new(:status, :headers, :body)

    class BodyTooLarge < StandardError; end
    class IncompleteBody < StandardError; end

    TRANSPORT_ERRORS = [
      Timeout::Error, SocketError, SystemCallError, IOError, OpenSSL::SSL::SSLError,
      Net::HTTPBadResponse, Net::HTTPHeaderSyntaxError, Zlib::Error, BodyTooLarge, IncompleteBody
    ].freeze

    # Compatibility point: Net::HTTP#write_timeout= exists from Ruby 2.6 only.
    TIMEOUT_SETTERS = [:open_timeout, :read_timeout, :write_timeout].select do |name|
      Net::HTTP.method_defined?("#{name}=")
    end.freeze

    # Returns the parsed URI, or raises ConfigurationError unless +url+ is an absolute https URL.
    def self.parse(url)
      uri = begin
        URI.parse(url.to_s)
      rescue URI::InvalidURIError
        nil
      end
      valid = uri.is_a?(URI::HTTPS) && !uri.host.nil? && !uri.host.empty?
      raise ConfigurationError, 'URL must be an absolute https URL' unless valid
      uri
    end

    # +options+: :ca_file, :open_timeout, :read_timeout, :write_timeout.
    def initialize(url, options = {})
      @uri = self.class.parse(url)
      @options = options
      @base_path = @uri.path.sub(%r{/+\z}, '')
      @http = nil
      @status_read = nil
    end

    # POSTs +body+ to +path+ (relative to the URL's own path). Redirects are never followed.
    def post(path, headers, body)
      request = Net::HTTP::Post.new(request_path(path))
      request['User-Agent'] = USER_AGENT
      headers.each { |name, value| request[name] = value }
      request.body = body
      perform(request)
    end

    def close
      http = @http
      @http = nil
      return unless http && http.started?
      begin
        http.finish
      rescue IOError, SystemCallError, OpenSSL::SSL::SSLError
        # Best effort: the socket may already be broken, and there is nothing left to do about it.
      end
    end

    private

    def request_path(path)
      full = @base_path + path
      full.empty? ? '/' : full
    end

    # The TransportError is raised after the rescue block so that it carries no cause.
    def perform(request)
      failure = nil
      response = begin
        exchange(request)
      rescue *TRANSPORT_ERRORS => e
        failure = e
        nil
      end
      return response if failure.nil?
      close
      raise TransportError.new("#{failure.class} while contacting #{@uri.host}", failure, @status_read)
    end

    def exchange(request)
      @status_read = nil
      body = String.new
      headers = {}
      status = nil
      declared = nil
      connection.request(request) do |response|
        status = response.code.to_i
        @status_read = status
        # Read before the body: Net::HTTP drops Content-Encoding once it decodes the body, and a decoded body
        # no longer matches Content-Length.
        declared = response['content-length'] if response['content-encoding'].nil?
        response.each_header { |name, value| headers[name] = value }
        response.read_body do |chunk|
          body << chunk
          raise BodyTooLarge, 'response body too large' if body.bytesize > MAX_BODY_BYTES
        end
      end
      # Net::HTTP ignores EOF by default, so a body that ends before Content-Length would look complete.
      raise IncompleteBody, 'response body shorter than Content-Length' if declared && body.bytesize < declared.to_i
      Response.new(status, headers, NotifyFcm.utf8_text(body.force_encoding(Encoding::UTF_8)))
    end

    def connection
      @http ||= build_http
      @http.start unless @http.started?
      @http
    end

    def build_http
      http = Net::HTTP.new(@uri.hostname, @uri.port)
      http.use_ssl = true
      http.verify_mode = OpenSSL::SSL::VERIFY_PEER
      http.ca_file = @options[:ca_file] if @options[:ca_file]
      TIMEOUT_SETTERS.each { |name| http.public_send("#{name}=", @options[name]) }
      http
    end
  end
end
