# frozen_string_literal: true

require 'rails_helper'

RSpec.describe '/api/v1/accounts' do
  include_context 'with API authentication'

  describe 'GET /api/v1/accounts?id[]=:id' do
    let(:account) { Fabricate(:account) }
    let(:other_account) { Fabricate(:account) }
    let(:scopes) { 'read:accounts' }

    it 'returns expected response' do
      get '/api/v1/accounts', headers: headers, params: { id: [account.id, other_account.id, 123_123] }

      expect(response).to have_http_status(200)
      expect(response.content_type)
        .to start_with('application/json')
      expect(response.parsed_body).to contain_exactly(
        hash_including(id: account.id.to_s),
        hash_including(id: other_account.id.to_s)
      )
    end
  end

  describe 'GET /api/v1/accounts/:id' do
    context 'when logged out' do
      let(:account) { Fabricate(:account) }

      it 'returns account entity as 200 OK', :aggregate_failures do
        get "/api/v1/accounts/#{account.id}"

        expect(response).to have_http_status(200)
        expect(response.content_type)
          .to start_with('application/json')
        expect(response.parsed_body[:id]).to eq(account.id.to_s)
      end
    end

    context 'when the account does not exist' do
      it 'returns http not found' do
        get '/api/v1/accounts/1'

        expect(response).to have_http_status(404)
        expect(response.content_type)
          .to start_with('application/json')
        expect(response.parsed_body[:error]).to eq('Record not found')
      end
    end

    context 'when requesting a permanently deleted account' do
      let(:other_account) { Fabricate(:account, requested_deletion: true) }

      before do
        get "/api/v1/accounts/#{other_account.id}"
      end

      it 'returns http not found' do
        expect(response).to have_http_status(404)
      end
    end

    context 'when requesting an account pending deletion' do
      let(:other_account) { Fabricate(:account) }

      before do
        other_account.mark_deleted!
        get "/api/v1/accounts/#{other_account.id}"
      end

      it 'returns http not found' do
        expect(response).to have_http_status(404)
      end
    end

    context 'when logged in' do
      subject do
        get "/api/v1/accounts/#{account.id}", headers: headers
      end

      let(:account) { Fabricate(:account) }
      let(:scopes) { 'read:accounts' }

      it 'returns account entity as 200 OK', :aggregate_failures do
        subject

        expect(response).to have_http_status(200)
        expect(response.content_type)
          .to start_with('application/json')
        expect(response.parsed_body[:id]).to eq(account.id.to_s)
      end

      it_behaves_like 'forbidden for wrong scope', 'write:statuses'
    end
  end

  describe 'POST /api/v1/accounts' do
    subject do
      post '/api/v1/accounts', headers: headers, params: { username: 'test', password: '12345678', email: 'hello@world.tld', agreement: agreement, date_of_birth: date_of_birth }
    end

    let(:client_app) { Fabricate(:application) }
    let(:token) { Fabricate(:client_credentials_token, application: client_app, scopes: 'read write') }
    let(:agreement) { nil }
    let(:date_of_birth) { nil }

    context 'when not using client credentials token' do
      let(:token) { Fabricate(:accessible_access_token, application: client_app, scopes: 'read write', resource_owner_id: user.id) }

      it 'returns http forbidden error' do
        subject

        expect(response).to have_http_status(403)
        expect(response.content_type)
          .to start_with('application/json')

        expect(response.parsed_body)
          .to include(
            error: 'This method requires an client credentials authentication'
          )
      end
    end

    context 'when missing username value' do
      subject do
        post '/api/v1/accounts', headers: headers, params: { password: '12345678', email: 'hello@world.tld', agreement: 'true' }
      end

      it 'returns http unprocessable entity with username error message' do
        expect { subject }
          .to not_change(User, :count)
          .and not_change(Account, :count)

        expect(response)
          .to have_http_status(422)
        expect(response.media_type)
          .to eq('application/json')
        expect(response.parsed_body)
          .to include(
            error: /Validation failed/,
            details: include(username: contain_exactly(include(error: 'ERR_BLANK', description: /can't be blank/)))
          )
      end
    end

    context 'when age verification is enabled' do
      before do
        Setting.min_age = 16
      end

      let(:agreement) { 'true' }

      context 'when date of birth is below age limit' do
        let(:date_of_birth) { 13.years.ago.strftime('%d.%m.%Y') }

        it 'returns http unprocessable entity' do
          expect { subject }
            .to not_change(User, :count)
            .and not_change(Account, :count)

          expect(response)
            .to have_http_status(422)
          expect(response.content_type)
            .to start_with('application/json')
          expect(response.parsed_body)
            .to include(
              error: /Validation failed/,
              details: include(date_of_birth: contain_exactly(include(error: 'ERR_BELOW_LIMIT', description: /below the age limit/)))
            )
        end
      end

      context 'when date of birth is over age limit' do
        let(:date_of_birth) { 17.years.ago.strftime('%d.%m.%Y') }

        it 'creates a user', :aggregate_failures do
          expect { subject }
            .to change(User, :count).by(1)
            .and change(Account, :count).by(1)

          expect(response)
            .to have_http_status(200)
          expect(response.content_type)
            .to start_with('application/json')
        end
      end

      context 'when date of birth is over age limit in ISO-8601 format' do
        let(:date_of_birth) { 17.years.ago.to_date.iso8601 }

        it 'creates a user', :aggregate_failures do
          expect { subject }
            .to change(User, :count).by(1)
            .and change(Account, :count).by(1)

          expect(response)
            .to have_http_status(200)
          expect(response.content_type)
            .to start_with('application/json')
        end
      end
    end

    context 'when given truthy agreement' do
      let(:agreement) { 'true' }

      it 'creates a user', :aggregate_failures do
        subject

        expect(response).to have_http_status(200)
        expect(response.content_type)
          .to start_with('application/json')
        expect(response.parsed_body)
          .to include(
            access_token: be_present,
            created_at: be_a(Integer),
            token_type: 'Bearer'
          )

        user = User.find_by(email: 'hello@world.tld')
        expect(user).to_not be_nil
        expect(user.created_by_application_id).to eq client_app.id
      end
    end

    context 'when given no agreement' do
      it 'returns http unprocessable entity' do
        subject

        expect(response).to have_http_status(422)
        expect(response.content_type)
          .to start_with('application/json')
      end
    end

    context 'when SSO account sign-up is enabled' do
      before do
        allow(ENV).to receive(:[]).and_call_original
        allow(ENV).to receive(:[]).with('SSO_ACCOUNT_SIGN_UP').and_return('true')
        allow(ENV).to receive(:[]).with('TRUSTED_REGISTRATION_CLIENT_IDS').and_return(nil)
      end

      let(:agreement) { 'true' }

      it 'rejects public API registration without creating a user' do
        expect { subject }
          .to not_change(User, :count)
          .and not_change(Account, :count)

        expect(response).to have_http_status(403)
      end

      context 'when app is in trusted list' do
        before do
          allow(ENV).to receive(:[]).with('TRUSTED_REGISTRATION_CLIENT_IDS').and_return(client_app.uid)
        end

        it 'preserves trusted registration' do
          expect { subject }
            .to change(User, :count).by(1)
            .and change(Account, :count).by(1)

          expect(response).to have_http_status(200)
          expect(response.parsed_body[:access_token]).to be_present
        end
      end
    end

    context 'when API registrations are disabled' do
      before do
        allow(ENV).to receive(:[]).and_call_original
        allow(ENV).to receive(:[]).with('DISABLE_API_REGISTRATIONS').and_return('true')
        allow(ENV).to receive(:[]).with('TRUSTED_REGISTRATION_CLIENT_IDS').and_return(nil)
        allow(ENV).to receive(:[]).with('WEB_SIGNUP_URL').and_return(nil)
      end

      let(:agreement) { 'true' }

      it 'returns 403 for untrusted app, telling the person where to sign up' do
        subject

        expect(response).to have_http_status(403)
        expect(response.parsed_body[:signup_url]).to end_with('/auth/sign_up')
        expect(response.parsed_body[:error]).to eq "To create an account, sign up at #{response.parsed_body[:signup_url]}"
      end

      context 'when WEB_SIGNUP_URL is set' do
        before do
          allow(ENV).to receive(:[]).with('WEB_SIGNUP_URL').and_return('https://join.example.com/signup')
        end

        it 'points the untrusted app at that URL' do
          subject

          expect(response).to have_http_status(403)
          expect(response.parsed_body).to include(
            error: 'To create an account, sign up at https://join.example.com/signup',
            signup_url: 'https://join.example.com/signup'
          )
        end
      end

      context 'when app is in trusted list' do
        before do
          allow(ENV).to receive(:[]).with('TRUSTED_REGISTRATION_CLIENT_IDS').and_return(client_app.uid)
        end

        it 'creates a user successfully' do
          subject

          expect(response).to have_http_status(200)
          expect(response.parsed_body[:access_token]).to_not be_blank
        end
      end

      context 'when app is in comma-separated trusted list' do
        before do
          allow(ENV).to receive(:[]).with('TRUSTED_REGISTRATION_CLIENT_IDS').and_return("other-id, #{client_app.uid}, another-id")
        end

        it 'creates a user successfully' do
          subject

          expect(response).to have_http_status(200)
          expect(response.parsed_body[:access_token]).to_not be_blank
        end
      end
    end

    context 'when registrations are closed but app is trusted' do
      before do
        Setting.registrations_mode = 'none'
        allow(ENV).to receive(:[]).and_call_original
        allow(ENV).to receive(:[]).with('DISABLE_API_REGISTRATIONS').and_return('true')
        allow(ENV).to receive(:[]).with('TRUSTED_REGISTRATION_CLIENT_IDS').and_return(client_app.uid)
        allow(ENV).to receive(:[]).with('WEB_SIGNUP_URL').and_return(nil)
      end

      let(:agreement) { 'true' }

      it 'creates a user even with registrations_mode none' do
        subject

        expect(response).to have_http_status(200)
        expect(response.parsed_body[:access_token]).to_not be_blank
      end

      it 'approves the trusted user despite closed registrations' do
        subject

        user = User.find_by(email: 'hello@world.tld')
        expect(user).to_not be_nil
        expect(user.approved?).to be true
      end
    end

    context 'when trusted app creates account (confirmation token)' do
      before do
        allow(ENV).to receive(:[]).and_call_original
        allow(ENV).to receive(:[]).with('DISABLE_API_REGISTRATIONS').and_return('true')
        allow(ENV).to receive(:[]).with('TRUSTED_REGISTRATION_CLIENT_IDS').and_return(client_app.uid)
        allow(ENV).to receive(:[]).with('WEB_SIGNUP_URL').and_return(nil)
      end

      let(:agreement) { 'true' }

      it 'includes confirmation_token in the response' do
        subject

        expect(response).to have_http_status(200)
        expect(response.parsed_body[:confirmation_token]).to be_present
      end

      it 'returns a token that matches the created user' do
        subject

        user = User.find_by(email: 'hello@world.tld')
        expect(user).to_not be_nil
        expect(user.confirmed?).to be false
        expect(user.confirmation_token).to eq(response.parsed_body[:confirmation_token])
      end

      it 'does not send a confirmation email' do
        ActiveJob::Base.queue_adapter = :test

        expect { subject }
          .to_not have_enqueued_job(ActionMailer::MailDeliveryJob)
          .with('UserMailer', 'confirmation_instructions', anything, anything)
      end
    end

    context 'when a trusted app passes sign_up_ip and limited' do
      subject do
        post '/api/v1/accounts', headers: headers, params: { username: 'test', password: '12345678', email: 'hello@world.tld', agreement: 'true' }.merge(extra_params), as: :json
      end

      before do
        allow(ENV).to receive(:[]).and_call_original
        allow(ENV).to receive(:[]).with('DISABLE_API_REGISTRATIONS').and_return('true')
        allow(ENV).to receive(:[]).with('TRUSTED_REGISTRATION_CLIENT_IDS').and_return(client_app.uid)
        allow(ENV).to receive(:[]).with('WEB_SIGNUP_URL').and_return(nil)
      end

      let(:extra_params) { {} }
      let(:user) { User.find_by(email: 'hello@world.tld') }

      it 'returns account_id, sign_up_ip and limited alongside the token', :aggregate_failures do
        subject

        expect(response).to have_http_status(200)
        expect(response.parsed_body).to include(
          account_id: user.account_id.to_s,
          sign_up_ip: '127.0.0.1',
          limited: false,
          approved: true,
          confirmation_token: user.confirmation_token
        )
      end

      context 'with a valid IPv4 sign_up_ip' do
        let(:extra_params) { { sign_up_ip: '203.0.113.7' } }

        it 'records it as the sign-up IP', :aggregate_failures do
          subject

          expect(response).to have_http_status(200)
          expect(user.sign_up_ip.to_s).to eq '203.0.113.7'
          expect(response.parsed_body[:sign_up_ip]).to eq '203.0.113.7'
        end
      end

      context 'with a valid IPv6 sign_up_ip' do
        let(:extra_params) { { sign_up_ip: '2001:db8::1' } }

        it 'records it as the sign-up IP' do
          subject

          expect(user.sign_up_ip.to_s).to eq '2001:db8::1'
        end
      end

      ['not-an-ip', '203.0.113.0/24', '203.0.113.7 ', '999.1.1.1', 'fe80::1%eth0'].each do |bad_ip|
        context "with an invalid sign_up_ip #{bad_ip.inspect}" do
          let(:extra_params) { { sign_up_ip: bad_ip } }

          it 'rejects the request without creating a user', :aggregate_failures do
            expect { subject }.to_not change(User, :count)
            expect(response).to have_http_status(422)
          end
        end
      end

      context 'when sign_up_ip is IP-blocked' do
        let(:extra_params) { { sign_up_ip: '203.0.113.7' } }

        before { Fabricate(:ip_block, ip: '203.0.113.0/24', severity: :sign_up_block) }

        it 'refuses the registration', :aggregate_failures do
          expect { subject }.to_not change(User, :count)
          expect(response).to have_http_status(403)
        end
      end

      context 'when sign_up_ip requires approval' do
        let(:extra_params) { { sign_up_ip: '203.0.113.7' } }

        before { Fabricate(:ip_block, ip: '203.0.113.0/24', severity: :sign_up_requires_approval) }

        it 'creates the user pending approval', :aggregate_failures do
          subject

          expect(response).to have_http_status(200)
          expect(user.approved?).to be false
          expect(response.parsed_body[:approved]).to be false
        end
      end

      context 'with limited: true' do
        let(:extra_params) { { limited: true } }

        it 'creates the account already limited, logged against the instance actor', :aggregate_failures do
          subject

          expect(response).to have_http_status(200)
          expect(response.parsed_body[:limited]).to be true
          expect(user.account.silenced?).to be true
          expect(Admin::ActionLog.where(action: 'silence', target: user.account, account: Account.representative)).to exist
          expect(user.account.strikes.where(action: :silence, account: Account.representative)).to exist
        end

        it 'does not email a moderation warning' do
          ActiveJob::Base.queue_adapter = :test

          expect { subject }
            .to_not have_enqueued_job(ActionMailer::MailDeliveryJob)
            .with('UserMailer', 'warning', anything, anything)
        end
      end
    end

    context 'when a non-trusted app passes sign_up_ip and limited' do
      subject do
        post '/api/v1/accounts', headers: headers, params: { username: 'test', password: '12345678', email: 'hello@world.tld', agreement: 'true', sign_up_ip: 'not-an-ip', limited: true }, as: :json
      end

      it 'ignores both', :aggregate_failures do
        subject

        user = User.find_by(email: 'hello@world.tld')
        expect(response).to have_http_status(200)
        expect(user.sign_up_ip.to_s).to eq '127.0.0.1'
        expect(user.account.silenced?).to be false
        expect(response.parsed_body).to_not have_key(:account_id)
      end
    end

    context 'when non-trusted app creates account (confirmation token)' do
      let(:agreement) { 'true' }

      it 'does not include confirmation_token in the response' do
        subject

        expect(response).to have_http_status(200)
        expect(response.parsed_body).to_not have_key(:confirmation_token)
      end
    end
  end

  describe 'POST /api/v1/accounts/:id/follow' do
    let(:scopes) { 'write:follows' }
    let(:other_account) { Fabricate(:account, username: 'bob', locked: locked) }

    context 'when posting to an other account' do
      subject do
        post "/api/v1/accounts/#{other_account.id}/follow", headers: headers
      end

      context 'with unlocked account' do
        let(:locked) { false }

        it 'creates a following relation between user and target user', :aggregate_failures do
          subject

          expect(response).to have_http_status(200)
          expect(response.content_type)
            .to start_with('application/json')

          expect(response.parsed_body)
            .to include(
              following: true,
              requested: false
            )

          expect(user.account.following?(other_account)).to be true
        end

        it_behaves_like 'forbidden for wrong scope', 'read:accounts'
      end

      context 'with locked account' do
        let(:locked) { true }

        it 'creates a follow request relation between user and target user', :aggregate_failures do
          subject

          expect(response).to have_http_status(200)
          expect(response.content_type)
            .to start_with('application/json')

          expect(response.parsed_body)
            .to include(
              following: false,
              requested: true
            )

          expect(user.account.requested?(other_account)).to be true
        end

        it_behaves_like 'forbidden for wrong scope', 'read:accounts'
      end
    end

    context 'when user tries to follow their own account' do
      subject do
        post "/api/v1/accounts/#{other_account.id}/follow", headers: headers
      end

      let(:locked) { false }
      let(:other_account) { user.account }

      it 'returns http forbidden and error message' do
        subject

        error_msg = I18n.t('accounts.self_follow_error')

        expect(response).to have_http_status(403)
        expect(response.parsed_body[:error]).to eq(error_msg)
      end

      it_behaves_like 'forbidden for wrong scope', 'read:accounts'
    end

    context 'when modifying follow options' do
      let(:locked) { false }

      before do
        user.account.follow!(other_account, reblogs: false, notify: false)
      end

      it 'changes reblogs option' do
        post "/api/v1/accounts/#{other_account.id}/follow", headers: headers, params: { reblogs: true }

        expect(response.parsed_body).to include({
          following: true,
          showing_reblogs: true,
          notifying: false,
        })
      end

      it 'changes notify option' do
        post "/api/v1/accounts/#{other_account.id}/follow", headers: headers, params: { notify: true }

        expect(response.parsed_body).to include({
          following: true,
          showing_reblogs: false,
          notifying: true,
        })
      end

      it 'changes languages option' do
        post "/api/v1/accounts/#{other_account.id}/follow", headers: headers, params: { languages: %w(en es) }

        expect(response.parsed_body).to include({
          following: true,
          showing_reblogs: false,
          notifying: false,
          languages: match_array(%w(en es)),
        })
      end
    end
  end

  describe 'POST /api/v1/accounts/:id/unfollow' do
    subject do
      post "/api/v1/accounts/#{other_account.id}/unfollow", headers: headers
    end

    let(:scopes) { 'write:follows' }
    let(:other_account) { Fabricate(:account, username: 'bob') }

    before do
      user.account.follow!(other_account)
    end

    it 'removes the following relation between user and target user', :aggregate_failures do
      subject

      expect(response).to have_http_status(200)
      expect(response.content_type)
        .to start_with('application/json')
      expect(user.account.following?(other_account)).to be false
    end

    it_behaves_like 'forbidden for wrong scope', 'read:accounts'
  end

  describe 'POST /api/v1/accounts/:id/remove_from_followers' do
    subject do
      post "/api/v1/accounts/#{other_account.id}/remove_from_followers", headers: headers
    end

    let(:scopes) { 'write:follows' }
    let(:other_account) { Fabricate(:account, username: 'bob') }

    before do
      other_account.follow!(user.account)
    end

    it 'removes the followed relation between user and target user', :aggregate_failures do
      subject

      expect(response).to have_http_status(200)
      expect(response.content_type)
        .to start_with('application/json')
      expect(user.account.followed_by?(other_account)).to be false
    end

    it_behaves_like 'forbidden for wrong scope', 'read:accounts'
  end

  describe 'POST /api/v1/accounts/:id/block' do
    subject do
      post "/api/v1/accounts/#{other_account.id}/block", headers: headers
    end

    let(:scopes) { 'write:blocks' }
    let(:other_account) { Fabricate(:account, username: 'bob') }

    before do
      user.account.follow!(other_account)
    end

    it 'creates a blocking relation', :aggregate_failures do
      subject

      expect(response).to have_http_status(200)
      expect(response.content_type)
        .to start_with('application/json')
      expect(user.account.following?(other_account)).to be false
      expect(user.account.blocking?(other_account)).to be true
    end

    it_behaves_like 'forbidden for wrong scope', 'read:accounts'
  end

  describe 'POST /api/v1/accounts/:id/unblock' do
    subject do
      post "/api/v1/accounts/#{other_account.id}/unblock", headers: headers
    end

    let(:scopes) { 'write:blocks' }
    let(:other_account) { Fabricate(:account, username: 'bob') }

    before do
      user.account.block!(other_account)
    end

    it 'removes the blocking relation between user and target user', :aggregate_failures do
      subject

      expect(response).to have_http_status(200)
      expect(response.content_type)
        .to start_with('application/json')
      expect(user.account.blocking?(other_account)).to be false
    end

    it_behaves_like 'forbidden for wrong scope', 'read:accounts'
  end

  describe 'POST /api/v1/accounts/:id/mute' do
    subject do
      post "/api/v1/accounts/#{other_account.id}/mute", headers: headers
    end

    let(:scopes) { 'write:mutes' }
    let(:other_account) { Fabricate(:account, username: 'bob') }

    before do
      user.account.follow!(other_account)
    end

    it 'mutes notifications', :aggregate_failures do
      subject

      expect(response).to have_http_status(200)
      expect(response.content_type)
        .to start_with('application/json')
      expect(user.account.following?(other_account)).to be true
      expect(user.account.muting?(other_account)).to be true
      expect(user.account.muting_notifications?(other_account)).to be true
    end

    it_behaves_like 'forbidden for wrong scope', 'read:accounts'
  end

  describe 'POST /api/v1/accounts/:id/mute with notifications set to false' do
    subject do
      post "/api/v1/accounts/#{other_account.id}/mute", headers: headers, params: { notifications: false }
    end

    let(:scopes) { 'write:mutes' }
    let(:other_account) { Fabricate(:account, username: 'bob') }

    before do
      user.account.follow!(other_account)
    end

    it 'does not mute notifications', :aggregate_failures do
      subject

      expect(response).to have_http_status(200)
      expect(response.content_type)
        .to start_with('application/json')
      expect(user.account.following?(other_account)).to be true
      expect(user.account.muting?(other_account)).to be true
      expect(user.account.muting_notifications?(other_account)).to be false
    end

    it_behaves_like 'forbidden for wrong scope', 'read:accounts'
  end

  describe 'POST /api/v1/accounts/:id/mute with nonzero duration set' do
    subject do
      post "/api/v1/accounts/#{other_account.id}/mute", headers: headers, params: { duration: 300 }
    end

    let(:scopes) { 'write:mutes' }
    let(:other_account) { Fabricate(:account, username: 'bob') }

    before do
      user.account.follow!(other_account)
    end

    it 'mutes notifications', :aggregate_failures do
      subject

      expect(response).to have_http_status(200)
      expect(response.content_type)
        .to start_with('application/json')
      expect(user.account.following?(other_account)).to be true
      expect(user.account.muting?(other_account)).to be true
      expect(user.account.muting_notifications?(other_account)).to be true
    end

    it_behaves_like 'forbidden for wrong scope', 'read:accounts'
  end

  describe 'POST /api/v1/accounts/:id/unmute' do
    subject do
      post "/api/v1/accounts/#{other_account.id}/unmute", headers: headers
    end

    let(:scopes) { 'write:mutes' }
    let(:other_account) { Fabricate(:account, username: 'bob') }

    before do
      user.account.mute!(other_account)
    end

    it 'removes the muting relation between user and target user', :aggregate_failures do
      subject

      expect(response).to have_http_status(200)
      expect(response.content_type)
        .to start_with('application/json')
      expect(user.account.muting?(other_account)).to be false
    end

    it_behaves_like 'forbidden for wrong scope', 'read:accounts'
  end
end
