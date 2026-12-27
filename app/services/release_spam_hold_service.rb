# frozen_string_literal: true

class ReleaseSpamHoldService < BaseService
  include Redisable

  def call(hold)
    ApplicationRecord.transaction do
      NotificationPermission.find_or_create_by!(account: hold.account, from_account: hold.from_account)
      hold.update!(released_at: Time.now.utc)
    end

    with_redis do |redis|
      redis.incr("notification_unfilter_jobs:#{hold.account_id}")
      redis.expire("notification_unfilter_jobs:#{hold.account_id}", 30.minutes.to_i)
    end

    UnfilterNotificationsWorker.perform_async(hold.account_id, hold.from_account_id)
  end
end
