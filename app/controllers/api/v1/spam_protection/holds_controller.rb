# frozen_string_literal: true

class Api::V1::SpamProtection::HoldsController < Api::BaseController
  LIMIT = 100

  before_action -> { doorkeeper_authorize! :read, :'read:notifications' }, only: :index
  before_action -> { doorkeeper_authorize! :write, :'write:notifications' }, only: :release
  before_action :require_user!

  def index
    @holds = holds.without_suspended.includes(:last_status, from_account: [:account_stat, :user]).order(id: :desc).limit(LIMIT)
    render json: @holds, each_serializer: REST::SpamHoldSerializer
  end

  def release
    ReleaseSpamHoldService.new.call(holds.find(params[:id]))
    render_empty
  end

  private

  def holds
    SpamHold.active.where(account: current_account)
  end
end
