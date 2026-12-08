# frozen_string_literal: true

class AppSignUpService < BaseService
  include RegistrationHelper

  attr_reader :user

  def call(app, remote_ip, params, trusted: false, limited: false)
    @app       = app
    @remote_ip = remote_ip
    @params    = params
    @trusted   = trusted
    @limited   = trusted && limited

    # Peachy: trusted registration apps skip the registrations-mode and invite checks, but the
    # IP they sign up from (the applicant's, when the app passes sign_up_ip) must not be blocked.
    raise Mastodon::NotPermittedError if trusted ? ip_blocked?(remote_ip) : !allowed_registration?(remote_ip, invite)

    ApplicationRecord.transaction do
      create_user!
      limit_account! if @limited
      create_access_token!
    end

    @access_token
  end

  private

  def create_user!
    @user = User.new(
      user_params.merge(created_by_application: @app, sign_up_ip: @remote_ip, password_confirmation: user_params[:password], account_attributes: account_params, invite_request_attributes: invite_request_params)
    )
    if @trusted
      @user.skip_confirmation_notification!
      @user.trusted_signup = true
    end
    @user.save!
  end

  # Peachy: same effect as an admin "limit" action, attributed to the instance actor, but without
  # emailing or notifying the person, who has only just signed up.
  def limit_account!
    account        = @user.account
    representative = Account.representative

    account.silence!
    representative.action_logs.create!(action: :silence, target: account)
    account.strikes.create!(account: representative, action: :silence, text: "Limited at sign-up by trusted registration app #{@app.name}")
  end

  def create_access_token!
    @access_token = Doorkeeper::AccessToken.create!(
      application: @app,
      resource_owner_id: @user.id,
      scopes: @app.scopes,
      expires_in: Doorkeeper.configuration.access_token_expires_in,
      use_refresh_token: Doorkeeper.configuration.refresh_token_enabled?
    )
  end

  def invite
    Invite.find_by(code: @params[:invite_code]) if @params[:invite_code].present?
  end

  def user_params
    @params.slice(:email, :password, :agreement, :locale, :time_zone, :invite_code, :date_of_birth)
  end

  def account_params
    @params.slice(:username)
  end

  def invite_request_params
    { text: @params[:reason] }
  end
end
