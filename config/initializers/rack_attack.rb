# frozen_string_literal: true

require 'doorkeeper/grape/authorization_decorator'

class Rack::Attack
  class Request
    def authenticated_token
      return @authenticated_token if defined?(@authenticated_token)

      @authenticated_token = Doorkeeper::OAuth::Token.authenticate(
        Doorkeeper::Grape::AuthorizationDecorator.new(self),
        *Doorkeeper.configuration.access_token_methods
      )
    end

    def remote_ip
      @remote_ip ||= (@env['action_dispatch.remote_ip'] || ip).to_s
    end

    def throttleable_remote_ip
      @throttleable_remote_ip ||= self.class.throttleable_ip(remote_ip)
    end

    def self.throttleable_ip(value)
      ip = IPAddr.new(value)

      if ip.ipv6?
        ip.mask(64)
      else
        ip
      end.to_s
    end

    # Peachy: TRUSTED_REGISTRATION_CLIENT_IDS apps (see TrustedRegistration) register accounts on
    # behalf of an external sign-up service, so every request comes from that service's own IP.
    # They are throttled by the applicant IP they pass as `sign_up_ip`; without one they are exempt
    # and the service applies its own limits.
    def trusted_registration_app?
      token = authenticated_token
      token.present? && token.accessible? && TrustedRegistration.application?(token.application)
    end

    def api_sign_up_throttle_key
      return throttleable_remote_ip unless trusted_registration_app?

      ip = sign_up_ip_param
      self.class.throttleable_ip(ip) if TrustedRegistration.valid_ip?(ip)
    end

    # Rack::Request#params does not parse JSON bodies, so go through ActionDispatch, which caches
    # the parsed parameters in the env for the controller.
    def sign_up_ip_param
      action_dispatch_request = ActionDispatch::Request.new(@env)
      action_dispatch_request.request_parameters['sign_up_ip'].presence || action_dispatch_request.query_parameters['sign_up_ip']
    rescue ActionController::BadRequest, ActionDispatch::Http::Parameters::ParseError
      nil
    end

    def authenticated_user_id
      authenticated_token&.resource_owner_id
    end

    def authenticated_token_id
      authenticated_token&.id
    end

    def warden_user_id
      @env['warden']&.user&.id
    end

    def unauthenticated?
      !authenticated_user_id
    end

    def api_request?
      path.start_with?('/api')
    end

    def path_matches?(other_path)
      /\A#{Regexp.escape(other_path)}(\..*)?\z/ =~ path
    end

    def web_request?
      !api_request?
    end

    def paging_request?
      params['page'].present? || params['min_id'].present? || params['max_id'].present? || params['since_id'].present?
    end

    def normalized_email
      email = params.dig('user', 'email')
      CanonicalEmailBlock.canonicalize_email(email) if email.is_a?(String) && email.present?
    end
  end

  Rack::Attack.blocklist('deny from blocklist') do |req|
    IpBlock.blocked?(req.remote_ip)
  end

  throttle('throttle_authenticated_api', limit: ENV['THROTTLE_AUTHENTICATED_API_LIMIT']&.to_i || 1_500, period: (ENV['THROTTLE_AUTHENTICATED_API_PERIOD_MINUTES']&.to_i || 5).minutes) do |req|
    req.authenticated_user_id if req.api_request?
  end

  throttle('throttle_per_token_api', limit: ENV['THROTTLE_PER_TOKEN_API_LIMIT']&.to_i || 300, period: (ENV['THROTTLE_PER_TOKEN_API_PERIOD_MINUTES']&.to_i || 5).minutes) do |req|
    req.authenticated_token_id if req.api_request?
  end

  throttle('throttle_unauthenticated_api', limit: ENV['THROTTLE_UNAUTHENTICATED_API_LIMIT']&.to_i || 300, period: (ENV['THROTTLE_UNAUTHENTICATED_API_PERIOD_MINUTES']&.to_i || 5).minutes) do |req|
    req.throttleable_remote_ip if req.api_request? && req.unauthenticated?
  end

  throttle('throttle_api_media', limit: ENV['THROTTLE_API_MEDIA_LIMIT']&.to_i || 30, period: (ENV['THROTTLE_API_MEDIA_PERIOD_MINUTES']&.to_i || 30).minutes) do |req|
    req.authenticated_user_id if req.post? && req.path.match?(%r{\A/api/v\d+/media\z}i)
  end

  throttle('throttle_media_proxy', limit: ENV['THROTTLE_MEDIA_PROXY_LIMIT']&.to_i || 30, period: (ENV['THROTTLE_MEDIA_PROXY_PERIOD_MINUTES']&.to_i || 10).minutes) do |req|
    req.throttleable_remote_ip if req.path.start_with?('/media_proxy')
  end

  throttle('throttle_api_sign_up', limit: ENV['THROTTLE_API_SIGN_UP_LIMIT']&.to_i || 5, period: (ENV['THROTTLE_API_SIGN_UP_PERIOD_MINUTES']&.to_i || 30).minutes) do |req|
    req.api_sign_up_throttle_key if req.post? && req.path == '/api/v1/accounts'
  end

  throttle('throttle_authenticated_paging', limit: ENV['THROTTLE_AUTHENTICATED_PAGING_LIMIT']&.to_i || 300, period: (ENV['THROTTLE_AUTHENTICATED_PAGING_PERIOD_MINUTES']&.to_i || 15).minutes) do |req|
    req.authenticated_user_id if req.paging_request?
  end

  throttle('throttle_unauthenticated_paging', limit: ENV['THROTTLE_UNAUTHENTICATED_PAGING_LIMIT']&.to_i || 300, period: (ENV['THROTTLE_UNAUTHENTICATED_PAGING_PERIOD_MINUTES']&.to_i || 15).minutes) do |req|
    req.throttleable_remote_ip if req.paging_request? && req.unauthenticated?
  end

  API_DELETE_REBLOG_REGEX = %r{\A/api/v1/statuses/\d+/unreblog\z}
  API_DELETE_STATUS_REGEX = %r{\A/api/v1/statuses/\d+\z}

  throttle('throttle_api_delete', limit: ENV['THROTTLE_API_DELETE_LIMIT']&.to_i || 30, period: (ENV['THROTTLE_API_DELETE_PERIOD_MINUTES']&.to_i || 30).minutes) do |req|
    req.authenticated_user_id if (req.post? && req.path.match?(API_DELETE_REBLOG_REGEX)) || (req.delete? && req.path.match?(API_DELETE_STATUS_REGEX))
  end

  throttle('throttle_oauth_application_registrations/ip', limit: ENV['THROTTLE_OAUTH_APPLICATION_REGISTRATIONS_IP_LIMIT']&.to_i || 5, period: (ENV['THROTTLE_OAUTH_APPLICATION_REGISTRATIONS_IP_PERIOD_MINUTES']&.to_i || 10).minutes) do |req|
    req.throttleable_remote_ip if req.post? && req.path == '/api/v1/apps'
  end

  throttle('throttle_sign_up_attempts/ip', limit: ENV['THROTTLE_SIGN_UP_ATTEMPTS_IP_LIMIT']&.to_i || 25, period: (ENV['THROTTLE_SIGN_UP_ATTEMPTS_IP_PERIOD_MINUTES']&.to_i || 5).minutes) do |req|
    req.throttleable_remote_ip if req.post? && req.path_matches?('/auth')
  end

  throttle('throttle_password_resets/ip', limit: ENV['THROTTLE_PASSWORD_RESETS_IP_LIMIT']&.to_i || 25, period: (ENV['THROTTLE_PASSWORD_RESETS_IP_PERIOD_MINUTES']&.to_i || 5).minutes) do |req|
    req.throttleable_remote_ip if req.post? && req.path_matches?('/auth/password')
  end

  throttle('throttle_password_resets/email', limit: ENV['THROTTLE_PASSWORD_RESETS_EMAIL_LIMIT']&.to_i || 5, period: (ENV['THROTTLE_PASSWORD_RESETS_EMAIL_PERIOD_MINUTES']&.to_i || 30).minutes) do |req|
    req.normalized_email if req.post? && req.path_matches?('/auth/password')
  end

  throttle('throttle_email_confirmations/ip', limit: ENV['THROTTLE_EMAIL_CONFIRMATIONS_IP_LIMIT']&.to_i || 25, period: (ENV['THROTTLE_EMAIL_CONFIRMATIONS_IP_PERIOD_MINUTES']&.to_i || 5).minutes) do |req|
    req.throttleable_remote_ip if (req.post? && (req.path_matches?('/auth/confirmation') || req.path == '/api/v1/emails/confirmations')) || ((req.put? || req.patch?) && req.path_matches?('/auth/setup'))
  end

  throttle('throttle_email_confirmations/email', limit: ENV['THROTTLE_EMAIL_CONFIRMATIONS_EMAIL_LIMIT']&.to_i || 5, period: (ENV['THROTTLE_EMAIL_CONFIRMATIONS_EMAIL_PERIOD_MINUTES']&.to_i || 30).minutes) do |req|
    if req.post? && req.path_matches?('/auth/confirmation')
      req.normalized_email
    elsif req.post? && req.path == '/api/v1/emails/confirmations'
      req.authenticated_user_id
    end
  end

  throttle('throttle_auth_setup/email', limit: 5, period: 10.minutes) do |req|
    req.normalized_email if (req.put? || req.patch?) && req.path_matches?('/auth/setup')
  end

  throttle('throttle_auth_setup/account', limit: 5, period: 10.minutes) do |req|
    req.warden_user_id if (req.put? || req.patch?) && req.path_matches?('/auth/setup')
  end

  throttle('throttle_login_attempts/ip', limit: ENV['THROTTLE_LOGIN_ATTEMPTS_IP_LIMIT']&.to_i || 25, period: (ENV['THROTTLE_LOGIN_ATTEMPTS_IP_PERIOD_MINUTES']&.to_i || 5).minutes) do |req|
    req.throttleable_remote_ip if req.post? && req.path_matches?('/auth/sign_in')
  end

  throttle('throttle_login_attempts/email', limit: ENV['THROTTLE_LOGIN_ATTEMPTS_EMAIL_LIMIT']&.to_i || 25, period: (ENV['THROTTLE_LOGIN_ATTEMPTS_EMAIL_PERIOD_MINUTES']&.to_i || 60).minutes) do |req|
    req.session[:attempt_user_id] || req.normalized_email if req.post? && req.path_matches?('/auth/sign_in')
  end

  throttle('throttle_password_change/account', limit: ENV['THROTTLE_PASSWORD_CHANGE_ACCOUNT_LIMIT']&.to_i || 10, period: (ENV['THROTTLE_PASSWORD_CHANGE_ACCOUNT_PERIOD_MINUTES']&.to_i || 10).minutes) do |req|
    req.warden_user_id if (req.put? || req.patch?) && (req.path_matches?('/auth') || req.path_matches?('/auth/password'))
  end

  self.throttled_responder = lambda do |request|
    now        = Time.now.utc
    match_data = request.env['rack.attack.match_data']

    headers = {
      'Content-Type' => 'application/json',
      'X-RateLimit-Limit' => match_data[:limit].to_s,
      'X-RateLimit-Remaining' => '0',
      'X-RateLimit-Reset' => (now + (match_data[:period] - (now.to_i % match_data[:period]))).iso8601(6),
    }

    [429, headers, [{ error: I18n.t('errors.429') }.to_json]]
  end
end
