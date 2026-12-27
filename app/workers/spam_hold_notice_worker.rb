# frozen_string_literal: true

# Tells a member that messages were blocked as spam: straight away the first
# time, then at most once a day. Sent from the local account named in
# SPAM_NOTICE_ACCOUNT; without it no notices are sent.
class SpamHoldNoticeWorker
  include Sidekiq::Worker
  include Redisable
  include Lockable

  INTERVAL = 1.day

  def perform(account_id)
    @recipient = Account.local.find(account_id)
    @sender    = Account.find_local(ENV['SPAM_NOTICE_ACCOUNT']) if ENV['SPAM_NOTICE_ACCOUNT'].present?

    return if @sender.nil? || @sender == @recipient || !@recipient.user&.setting_spam_protection_notices

    with_redis_lock("spam_hold_notice:#{account_id}") { notify_or_defer! }
  rescue ActiveRecord::RecordNotFound
    true
  end

  private

  def notify_or_defer!
    holds = SpamHold.active.without_suspended.where(account: @recipient, noticed_at: nil).to_a
    return if holds.empty?

    last_notice = SpamHold.where(account: @recipient).maximum(:noticed_at)
    return defer_until!(last_notice + INTERVAL) if last_notice.present? && last_notice > INTERVAL.ago

    # The senders are deliberately not named: a handle in the text would mention
    # them and deliver this message to the spammer.
    PostStatusService.new.call(@sender, text: text(holds.size), visibility: 'direct', allowed_mentions: [@recipient.id])
    SpamHold.where(id: holds.map(&:id)).update_all(noticed_at: Time.now.utc)
  end

  def defer_until!(time)
    wait = [(time - Time.now.utc).ceil, 1].max
    self.class.perform_in(wait, @recipient.id) if redis.set("spam_hold_notice_deferred:#{@recipient.id}", 1, nx: true, ex: wait)
  end

  def text(count)
    I18n.with_locale(@recipient.user_locale || I18n.default_locale) do
      I18n.t('spam_protection.notice', count: count, acct: @recipient.username, url: review_url)
    end
  end

  def review_url
    ENV.fetch('SPAM_PROTECTION_URL', 'https://members.theatl.social/account/filtering')
  end
end
