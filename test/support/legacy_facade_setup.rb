# frozen_string_literal: true

# Shared setup of the tests that drive NOTIFY_FCM against the emulator: the service account is reachable only through
# GOOGLE_APPLICATION_CREDENTIALS and NOTIFY_FCM.default_options, as in code written for 1.x.
module LegacyFacadeSetup
  def setup
    @emulator = start_emulator(retry_after: '31')
    @credentials = Tempfile.new(['service_account', '.json'])
    @credentials.write(@emulator.account.to_json)
    @credentials.flush
    @previous_environment = ENV['GOOGLE_APPLICATION_CREDENTIALS']
    ENV['GOOGLE_APPLICATION_CREDENTIALS'] = @credentials.path
    @previous_options = NOTIFY_FCM.default_options.dup
    NOTIFY_FCM.default_options.merge!(endpoint: @emulator.url, token_uri: @emulator.token_uri, ca_file: TestTls.ca_file,
                                      concurrency: 1)
  end

  def teardown
    NOTIFY_FCM.default_options.replace(@previous_options)
    ENV['GOOGLE_APPLICATION_CREDENTIALS'] = @previous_environment
    @credentials.close!
  end

  def sent(index = 0)
    @emulator.messages[index]['message']
  end

  def legacy(*arguments)
    fcm = nil
    @output = capture_stderr { fcm = NOTIFY_FCM.new(*arguments) }
    fcm.body = 'B'
    fcm
  end
end
