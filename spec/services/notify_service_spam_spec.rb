# frozen_string_literal: true

require 'rails_helper'

RSpec.describe NotifyService do
  describe 'spam protection' do
    let(:recipient) { Fabricate(:user).account }
    let(:text) { '<p>hiii i&#39;m new here :) come say hi <a href="https://t.me/m/abc">https://t.me/m/abc</a></p>' }
    let(:sender) { remote_account('spam.example') }

    def remote_account(domain, created_at: 2.days.ago)
      Fabricate(:account, domain: domain, created_at: created_at)
    end

    def deliver(from: sender, to: recipient, body: text, visibility: :direct)
      status = Fabricate(:status, account: from, text: body, visibility: visibility)
      mention = Fabricate(:mention, account: to, status: status)
      described_class.new.call(to, :mention, mention)
      Notification.find_by(activity: mention)
    end

    before { NotificationPolicy.create!(account: recipient, for_private_mentions: :accept) }

    it 'holds a contact link from a new account on a tiny server without a notification request or conversation' do
      expect(deliver).to be_filtered
      expect(SpamHold.active.sole).to have_attributes(account: recipient, from_account: sender, reason: 'contact_link')
      expect(NotificationRequest.count).to eq 0
      expect(AccountConversation.where(account: recipient)).to be_empty
      expect(SpamHoldNoticeWorker).to have_enqueued_sidekiq_job(recipient.id)
    end

    it 'holds everything else the held sender does, with one notice' do
      deliver
      expect(deliver(body: 'hello?')).to be_filtered
      expect(deliver(body: 'hello?', visibility: :public)).to be_filtered
      expect(SpamHoldNoticeWorker.jobs.size).to eq 1
    end

    it 'delivers after release and restores the held message' do
      held = deliver
      Sidekiq::Testing.inline! { ReleaseSpamHoldService.new.call(SpamHold.sole) }
      expect(held.reload).to_not be_filtered
      expect(AccountConversation.where(account: recipient).count).to eq 1
      expect(deliver).to_not be_filtered
    end

    it 'delivers when the member turned protection off' do
      recipient.user.update!(settings_attributes: { 'spam_protection' => false })
      expect(deliver).to_not be_filtered
    end

    it 'delivers from people the member follows or has written to' do
      recipient.follow!(sender)
      expect(deliver).to_not be_filtered
      contacted = remote_account('other.example')
      Fabricate(:mention, account: contacted, status: Fabricate(:status, account: recipient))
      expect(deliver(from: contacted)).to_not be_filtered
    end

    it 'delivers ordinary messages, older accounts, established servers and public mentions' do
      Fabricate.times(6, :account, domain: 'big.example')
      expect(deliver(body: 'hi, are you going on Saturday?')).to_not be_filtered
      expect(deliver(visibility: :public)).to_not be_filtered
      expect(deliver(from: remote_account('old.example', created_at: 2.years.ago), body: "#{text} old")).to_not be_filtered
      expect(deliver(from: remote_account('big.example'), body: "#{text} big")).to_not be_filtered
    end

    it 'does not mistake other domains for contact links' do
      expect(deliver(body: 'https://chat.me/abc https://wat.me/x')).to_not be_filtered
    end

    it 'holds the third copy of the same link message, even across servers' do
      body = ->(name) { "@#{name} have a look https://shop.example/x" }
      results = Array.new(3) do |i|
        deliver(from: remote_account("s#{i}.example", created_at: 2.years.ago), to: Fabricate(:user, settings: {}).account.tap { |a| NotificationPolicy.create!(account: a, for_private_mentions: :accept) }, body: body.call("user#{i}"))
      end
      expect(results.map(&:filtered?)).to eq [false, false, true]
    end

    it 'does not count one group message as repeats' do
      status = Fabricate(:status, account: sender, text: 'party https://event.example', visibility: :direct)
      results = Array.new(4) do
        member = Fabricate(:user).account
        NotificationPolicy.create!(account: member, for_private_mentions: :accept)
        mention = Fabricate(:mention, account: member, status: status)
        described_class.new.call(member, :mention, mention)
        Notification.find_by(activity: mention).filtered?
      end
      expect(results).to all(be false)
    end
  end
end
