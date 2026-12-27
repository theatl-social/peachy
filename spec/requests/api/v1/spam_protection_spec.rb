# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Spam protection API' do
  include_context 'with API authentication', oauth_scopes: 'read write'

  it 'shows and updates settings, leaving omitted ones alone' do
    get '/api/v1/spam_protection', headers: headers
    expect(response.parsed_body).to eq('enabled' => true, 'notices' => true)
    put '/api/v1/spam_protection', headers: headers, params: { enabled: false }
    expect(response.parsed_body).to eq('enabled' => false, 'notices' => true)
    expect(user.reload.setting_spam_protection).to be false
  end

  it 'lists and releases only the member\'s own active holds' do
    status = Fabricate(:status, visibility: :direct, account: Fabricate(:account, domain: 'spam.example'))
    Fabricate(:mention, account: user.account, status: status)
    hold = Fabricate(:spam_hold, account: user.account, from_account: status.account, last_status: status)
    other = Fabricate(:spam_hold)

    get '/api/v1/spam_protection/holds', headers: headers
    expect(response.parsed_body.pluck('id')).to eq [hold.id.to_s]
    expect(response.parsed_body.first.dig('last_status', 'id')).to eq status.id.to_s

    post "/api/v1/spam_protection/holds/#{other.id}/release", headers: headers
    expect(response).to have_http_status(404)
    post "/api/v1/spam_protection/holds/#{hold.id}/release", headers: headers
    expect(response).to have_http_status(200)
    expect(hold.reload.released_at).to be_present
  end

  it 'requires authentication' do
    get '/api/v1/spam_protection/holds'
    expect(response).to have_http_status(401)
  end
end
