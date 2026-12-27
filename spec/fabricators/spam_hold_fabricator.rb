# frozen_string_literal: true

Fabricator(:spam_hold) do
  account
  from_account { Fabricate(:account, domain: 'spam.example') }
  reason :contact_link
end
