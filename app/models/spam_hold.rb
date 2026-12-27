# frozen_string_literal: true

# A sender whose messages to one member are held as suspected spam. The held
# notifications are marked as filtered; releasing the hold restores them.
class SpamHold < ApplicationRecord
  belongs_to :account
  belongs_to :from_account, class_name: 'Account'
  belongs_to :last_status, class_name: 'Status', optional: true

  enum :reason, { contact_link: 0, repeated_message: 1 }, suffix: :reason

  scope :active, -> { where(released_at: nil) }
  scope :without_suspended, -> { joins(:from_account).merge(Account.without_suspended) }

  def self.hold!(account:, from_account:, reason:, status:)
    hold = create_or_find_by!(account: account, from_account: from_account) do |new_hold|
      new_hold.reason = reason
      new_hold.last_status = status
    end
    hold.update!(reason: reason, last_status: status, released_at: nil, noticed_at: nil) unless hold.previously_new_record?

    # Held senders are reviewed on the member site, not in "Filtered notifications"
    NotificationRequest.where(account: account, from_account: from_account).destroy_all
    hold
  end
end
