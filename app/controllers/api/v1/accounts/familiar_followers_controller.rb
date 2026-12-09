# frozen_string_literal: true

class Api::V1::Accounts::FamiliarFollowersController < Api::BaseController
  before_action -> { doorkeeper_authorize! :read, :'read:follows' }
  before_action :require_user!

  def index
    result = native_familiar_followers if request.headers['X-Qsql-Native'] == '1'
    render json: result || familiar_followers.accounts, each_serializer: REST::FamiliarFollowersSerializer
  end

  private

  def familiar_followers
    accounts = Account.without_suspended.where(id: account_ids).select(:id, :hide_collections)
    FamiliarFollowersPresenter.new(accounts, current_user.account_id)
  end

  def native_familiar_followers
    ActiveSupport::Notifications.instrument('native.web_client_read', endpoint: :familiar_followers) do |event|
      result = familiar_followers_fallback || NativeFamiliarFollowers.load(account_ids, current_user.account_id)
      event[:path] = result.is_a?(Symbol) ? :fallback : :native
      event[:reason] = result.is_a?(Symbol) ? result : :supported
      result unless result.is_a?(Symbol)
    end
  end

  def familiar_followers_fallback
    return :unsupported_method unless request.get?
    return :read_replica if replica_enabled? || ApplicationRecord.current_role != ActiveRecord::Base.current_role
    return :unsupported_params unless (params.keys - %w(controller action format id)).empty? && [nil, 'json'].include?(params[:format])
    return :unsupported_account_id unless Array(params[:id]).all? { |id| id.is_a?(String) && id.match?(/\A[1-9]\d{0,18}\z/) && id.to_i < 2**63 }

    nil
  end

  def account_ids
    Array(params[:id]).map(&:to_i)
  end
end
