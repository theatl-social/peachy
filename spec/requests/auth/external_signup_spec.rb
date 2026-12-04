# frozen_string_literal: true

require 'rails_helper'

# Peachy: Mastodon's own signup form sends people to external signup software
# (the member site) when WEB_SIGNUP_URL or SSO_ACCOUNT_SIGN_UP is set.
RSpec.describe 'External signup redirect' do
  let(:signup_url) { 'https://join.example.com/signup' }
  let(:web_signup_url) { nil }
  let(:sso_account_sign_up) { nil }

  before do
    Setting.registrations_mode = 'open'
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with('WEB_SIGNUP_URL').and_return(web_signup_url)
    allow(ENV).to receive(:[]).with('SSO_ACCOUNT_SIGN_UP').and_return(sso_account_sign_up)
  end

  context 'when no external signup URL is set' do
    it 'shows the signup form' do
      get new_user_registration_path

      expect(response).to have_http_status(200)
    end
  end

  context 'when WEB_SIGNUP_URL is set' do
    let(:web_signup_url) { signup_url }

    it 'redirects the signup page' do
      get new_user_registration_path

      expect(response).to redirect_to(signup_url)
    end

    it 'redirects an invite link without a valid invite' do
      get public_invite_path(invite_code: 'not-a-real-code')

      expect(response).to redirect_to(signup_url)
    end

    it 'refuses a direct form submission without creating the account' do
      post user_registration_path, params: { user: { account_attributes: { username: 'bypass' }, email: 'bypass@example.com', password: '12345678', password_confirmation: '12345678', agreement: 'true' } }

      expect(response).to redirect_to(signup_url)
      expect(User.find_by(email: 'bypass@example.com')).to be_nil
    end

    it 'redirects an app sending people to sign up through OAuth' do
      app = Fabricate(:application, redirect_uri: 'urn:ietf:wg:oauth:2.0:oob')

      get oauth_authorization_path(client_id: app.uid, redirect_uri: app.redirect_uri, response_type: 'code', scope: 'read', prompt: 'create')
      follow_redirect!

      expect(response).to redirect_to(signup_url)
    end

    context 'with a valid invite' do
      let(:invite) { Fabricate(:invite) }

      it 'shows the signup form' do
        get public_invite_path(invite_code: invite.code)

        expect(response).to_not redirect_to(signup_url)
      end
    end
  end

  context 'when only SSO_ACCOUNT_SIGN_UP is set' do
    let(:sso_account_sign_up) { signup_url }

    it 'redirects the signup page' do
      get new_user_registration_path

      expect(response).to redirect_to(signup_url)
    end
  end
end
