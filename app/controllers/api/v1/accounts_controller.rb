# frozen_string_literal: true

class Api::V1::AccountsController < Api::BaseController
  include DeprecationConcern
  include RegistrationHelper

  before_action -> { authorize_if_got_token! :read, :'read:accounts' }, except: [:create, :follow, :unfollow, :remove_from_followers, :block, :unblock, :mute, :unmute]
  before_action -> { doorkeeper_authorize! :follow, :write, :'write:follows' }, only: [:follow, :unfollow, :remove_from_followers]
  before_action -> { doorkeeper_authorize! :follow, :write, :'write:mutes' }, only: [:mute, :unmute]
  before_action -> { doorkeeper_authorize! :follow, :write, :'write:blocks' }, only: [:block, :unblock]
  before_action -> { doorkeeper_authorize! :write, :'write:accounts' }, only: [:create]

  before_action :require_user!, except: [:index, :show, :create]
  before_action :require_client_credentials!, only: [:create]
  before_action :set_account, except: [:index, :create]
  before_action :set_accounts, only: [:index]
  before_action :check_account_approval, except: [:index, :create]
  before_action :check_account_confirmation, except: [:index, :create]
  before_action :check_enabled_registrations, only: [:create]
  before_action :check_accounts_limit, only: [:index]
  before_action :check_following_self, only: [:follow]

  skip_before_action :require_authenticated_user!, only: :create

  override_rate_limit_headers :follow, family: :follows

  deprecate_api '2026-10-01', only: :create

  def index
    render json: @accounts, each_serializer: REST::AccountSerializer
  end

  def show
    cache_if_unauthenticated!
    render json: @account, serializer: REST::AccountSerializer
  end

  def create
    return render(json: { error: 'sign_up_ip must be a single IPv4 or IPv6 address' }, status: 422) if invalid_trusted_sign_up_ip?

    service  = AppSignUpService.new
    token    = service.call(doorkeeper_token.application, sign_up_ip, account_params, trusted: trusted_registration_app?, limited: trusted_registration_app? && truthy_param?(:limited))
    response = Doorkeeper::OAuth::TokenResponse.new(token)

    headers.merge!(response.headers)

    body = response.body
    body = body.merge(trusted_registration_response(service.user)) if trusted_registration_app?

    self.response_body = body.to_json
    self.status        = response.status
  rescue ActiveRecord::RecordInvalid => e
    render json: ValidationErrorFormatter.new(e, 'account.username': :username, 'invite_request.text': :reason).as_json, status: 422
  end

  def follow
    follow  = FollowService.new.call(current_user.account, @account, reblogs: params.key?(:reblogs) ? truthy_param?(:reblogs) : nil, notify: params.key?(:notify) ? truthy_param?(:notify) : nil, languages: params.key?(:languages) ? params[:languages] : nil, with_rate_limit: true, ref: params[:ref])
    options = @account.locked? || current_user.account.silenced? ? {} : { following_map: { @account.id => { reblogs: follow.show_reblogs?, notify: follow.notify?, languages: follow.languages } }, requested_map: { @account.id => false } }

    render json: @account, serializer: REST::RelationshipSerializer, relationships: relationships(**options)
  end

  def block
    BlockService.new.call(current_user.account, @account)
    render json: @account, serializer: REST::RelationshipSerializer, relationships: relationships
  end

  def mute
    MuteService.new.call(current_user.account, @account, notifications: truthy_param?(:notifications), duration: params[:duration].to_i)
    render json: @account, serializer: REST::RelationshipSerializer, relationships: relationships
  end

  def unfollow
    UnfollowService.new.call(current_user.account, @account)
    render json: @account, serializer: REST::RelationshipSerializer, relationships: relationships
  end

  def remove_from_followers
    RemoveFromFollowersService.new.call(current_user.account, @account)
    render json: @account, serializer: REST::RelationshipSerializer, relationships: relationships
  end

  def unblock
    UnblockService.new.call(current_user.account, @account)
    render json: @account, serializer: REST::RelationshipSerializer, relationships: relationships
  end

  def unmute
    UnmuteService.new.call(current_user.account, @account)
    render json: @account, serializer: REST::RelationshipSerializer, relationships: relationships
  end

  private

  def set_account
    @account = Account.without_requested_deletion.find(params[:id])
  end

  def set_accounts
    @accounts = Account.where(id: account_ids).without_unapproved.without_requested_deletion
  end

  def check_account_approval
    raise(ActiveRecord::RecordNotFound) if @account.local? && @account.user_pending?
  end

  def check_account_confirmation
    raise(ActiveRecord::RecordNotFound) if @account.local? && !@account.user_confirmed?
  end

  def check_accounts_limit
    raise(Mastodon::ValidationError) if account_ids.size > DEFAULT_ACCOUNTS_LIMIT
  end

  def check_following_self
    render json: { error: I18n.t('accounts.self_follow_error') }, status: 403 if current_user.account.id == @account.id
  end

  def relationships(**)
    AccountRelationshipsPresenter.new([@account], current_user.account_id, **)
  end

  def account_ids
    Array(accounts_params[:id]).uniq.map(&:to_i)
  end

  def accounts_params
    params.permit(id: [])
  end

  def account_params
    params.permit(:username, :email, :password, :agreement, :locale, :reason, :time_zone, :invite_code, :date_of_birth)
  end

  def invite
    Invite.find_by(code: params[:invite_code]) if params[:invite_code].present?
  end

  def check_enabled_registrations
    return if trusted_registration_app?

    if api_registrations_disabled?
      # Most apps show only `error` to the person signing up, so it carries the URL.
      render json: {
        error: "To create an account, sign up at #{web_signup_url}",
        error_description: 'Please sign up via our website instead',
        signup_url: web_signup_url,
      }, status: 403
      return
    end

    forbidden if ENV['SSO_ACCOUNT_SIGN_UP'].present? || !allowed_registration?(request.remote_ip, invite)
  end

  def api_registrations_disabled?
    ENV['DISABLE_API_REGISTRATIONS'] == 'true'
  end

  def web_signup_url
    ENV['WEB_SIGNUP_URL'].presence || ENV['SSO_ACCOUNT_SIGN_UP'].presence || new_user_registration_url
  end

  def trusted_registration_app?
    TrustedRegistration.application?(doorkeeper_token&.application)
  end

  # Peachy: a trusted registration app may pass the applicant's IP as `sign_up_ip`. It is recorded
  # as the user's sign_up_ip and checked against IP blocks in place of the app server's own IP.
  # Anyone else's `sign_up_ip` is ignored, and X-Forwarded-For is never consulted for this.
  def sign_up_ip
    trusted_registration_app? && params[:sign_up_ip].present? ? params[:sign_up_ip] : request.remote_ip
  end

  def invalid_trusted_sign_up_ip?
    trusted_registration_app? && params[:sign_up_ip].present? && !TrustedRegistration.valid_ip?(params[:sign_up_ip])
  end

  def trusted_registration_response(user)
    {
      account_id: user.account_id.to_s,
      sign_up_ip: user.sign_up_ip.to_s,
      limited: user.account.silenced?,
      approved: user.approved?,
    }.tap do |extra|
      extra[:confirmation_token] = user.confirmation_token if user.confirmation_token.present?
    end
  end
end
