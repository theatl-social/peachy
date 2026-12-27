# frozen_string_literal: true

class Api::V1::SpamProtectionsController < Api::BaseController
  before_action -> { doorkeeper_authorize! :read, :'read:notifications' }, only: :show
  before_action -> { doorkeeper_authorize! :write, :'write:notifications' }, only: :update
  before_action :require_user!

  def show
    render_settings
  end

  def update
    attributes = {}
    attributes['spam_protection'] = truthy_param?(:enabled) if params.key?(:enabled)
    attributes['spam_protection_notices'] = truthy_param?(:notices) if params.key?(:notices)
    current_user.update!(settings_attributes: attributes)
    render_settings
  end

  private

  def render_settings
    render json: {
      enabled: current_user.setting_spam_protection,
      notices: current_user.setting_spam_protection_notices,
    }
  end
end
