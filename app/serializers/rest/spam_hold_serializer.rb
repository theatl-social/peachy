# frozen_string_literal: true

class REST::SpamHoldSerializer < ActiveModel::Serializer
  attributes :id, :reason, :created_at

  belongs_to :from_account, key: :account, serializer: REST::AccountSerializer
  belongs_to :last_status, serializer: REST::StatusSerializer

  def id
    object.id.to_s
  end
end
