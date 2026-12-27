# frozen_string_literal: true

# Rules for private messages from remote senders the member has no relationship
# with. Message text is only examined here and is never sent to another service.
class InboundSpamDetector
  include Redisable

  NEW_ACCOUNT_AGE = 30.days.freeze
  TINY_SERVER_ACCOUNTS = 5
  REPEAT_THRESHOLD = 3
  REPEAT_WINDOW = 2.days.freeze

  CONTACT_LINK_RE = %r{(?<![\w.-])(?:t\.me|telegram\.(?:me|dog)|wa\.me|(?:api|chat)\.whatsapp\.com|signal\.me)/}i
  LINK_RE = %r{https?://}i

  def initialize(recipient, status)
    @recipient = recipient
    @status    = status
    @sender    = status.account
  end

  # @return [Symbol, nil] the reason for holding the message
  def reason
    repeated = repeated_message?

    if contact_link_from_throwaway_account?
      :contact_link
    elsif repeated
      :repeated_message
    end
  end

  private

  def contact_link_from_throwaway_account?
    text.match?(CONTACT_LINK_RE) &&
      @sender.created_at > NEW_ACCOUNT_AGE.ago &&
      Account.where(domain: @sender.domain).limit(TINY_SERVER_ACCOUNTS + 1).count <= TINY_SERVER_ACCOUNTS
  end

  # The same text with a link, sent separately to several members. Statuses are
  # counted as well as members so one group message does not match.
  def repeated_message?
    return false if fingerprint.nil?

    key = "inbound_spam:#{fingerprint}"

    members, statuses = redis.pipelined do |pipeline|
      pipeline.sadd("#{key}:members", @recipient.id)
      pipeline.sadd("#{key}:statuses", @status.id)
      pipeline.expire("#{key}:members", REPEAT_WINDOW.to_i)
      pipeline.expire("#{key}:statuses", REPEAT_WINDOW.to_i)
      pipeline.scard("#{key}:members")
      pipeline.scard("#{key}:statuses")
    end.last(2)

    members >= REPEAT_THRESHOLD && statuses >= REPEAT_THRESHOLD
  end

  def fingerprint
    return @fingerprint if defined?(@fingerprint)

    @fingerprint = (Digest::SHA256.hexdigest(text.gsub(/(?<!\S)@\S+/, '').squish) if text.match?(LINK_RE))
  end

  def text
    @text ||= PlainTextFormatter.new(@status.text, @status.local?).to_s.unicode_normalize(:nfkc).downcase
  end
end
