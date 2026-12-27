# frozen_string_literal: true

require 'rails_helper'

RSpec.describe SpamHoldNoticeWorker do
  let(:recipient) { Fabricate(:user).account }
  let(:notices) { Status.where(account: official) }
  let!(:official) { Fabricate(:user, account: Fabricate(:account, username: 'safety')).account }

  around { |example| ClimateControl.modify(SPAM_NOTICE_ACCOUNT: 'safety') { example.run } }

  it 'sends one private notice that mentions only the member' do
    hold = Fabricate(:spam_hold, account: recipient)
    2.times { described_class.new.perform(recipient.id) }
    expect(notices.sole).to have_attributes(visibility: 'direct')
    expect(notices.sole.mentions.map(&:account)).to eq [recipient]
    expect(notices.sole.text).to include('/account/filtering').and not_include(hold.from_account.username)
  end

  it 'defers further notices to once a day' do
    Fabricate(:spam_hold, account: recipient)
    described_class.new.perform(recipient.id)
    Fabricate(:spam_hold, account: recipient)
    2.times { described_class.new.perform(recipient.id) }
    expect(notices.count).to eq 1
    expect(described_class.jobs.size).to eq 1
    travel_to(25.hours.from_now) { described_class.new.perform(recipient.id) }
    expect(notices.count).to eq 2
  end

  it 'respects the notice setting' do
    recipient.user.update!(settings_attributes: { 'spam_protection_notices' => false })
    Fabricate(:spam_hold, account: recipient)
    described_class.new.perform(recipient.id)
    expect(notices.count).to eq 0
  end
end
