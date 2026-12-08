# frozen_string_literal: true

require 'resolv'

# Peachy: OAuth apps listed in TRUSTED_REGISTRATION_CLIENT_IDS register accounts on behalf of an
# external sign-up service (the member site). Shared by Api::V1::AccountsController and the
# Rack::Attack sign-up throttle so both agree on which apps are trusted and which IPs are valid.
module TrustedRegistration
  module_function

  def client_ids
    ENV['TRUSTED_REGISTRATION_CLIENT_IDS']&.split(',')&.map(&:strip)&.compact_blank || []
  end

  def application?(application)
    return false if application.nil?

    ids = client_ids
    ids.any? && application.uid.in?(ids)
  end

  # Strict single-address check: no CIDR prefixes, zone ids, hostnames or surrounding whitespace.
  def valid_ip?(value)
    return false unless value.is_a?(String) && !value.include?('%')

    value.match?(Resolv::IPv4::Regex) || value.match?(Resolv::IPv6::Regex)
  end
end
