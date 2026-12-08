# frozen_string_literal: true

class Api::V1::Accounts::RelationshipsController < Api::BaseController
  before_action -> { doorkeeper_authorize! :read, :'read:follows' }
  before_action :require_user!

  def index
    result = native_relationships if request.headers['X-Qsql-Native'] == '1'
    accounts, presenter = result || stock_relationships

    render json: accounts, each_serializer: REST::RelationshipSerializer, relationships: presenter
  end

  private

  def stock_relationships
    accounts = Account.without_requested_deletion.where(id: account_ids).select(:id, :domain)
    accounts.merge!(Account.without_suspended) unless truthy_param?(:with_suspended)
    [accounts, AccountRelationshipsPresenter.new(accounts, current_user.account_id)]
  end

  def native_relationships
    ActiveSupport::Notifications.instrument('native.polled_read', endpoint: :relationships) do |event|
      reason = relationships_fallback
      event[:path] = reason ? :fallback : :native
      event[:reason] = reason || :supported
      next if reason

      accounts = NativeAccountRelationshipsPresenter.targets(account_ids, with_suspended: truthy_param?(:with_suspended))
      [accounts, NativeAccountRelationshipsPresenter.new(accounts, current_user.account_id)]
    end
  end

  def relationships_fallback
    return :unsupported_method unless request.get?
    return :read_replica if replica_enabled? || ApplicationRecord.current_role != ActiveRecord::Base.current_role
    return :unsupported_params unless (params.keys - %w(controller action format id with_suspended)).empty? && [nil, 'json'].include?(params[:format])
    return :unsupported_account_id unless Array(params[:id]).all? { |id| id.is_a?(String) && id.match?(/\A[1-9]\d{0,18}\z/) && id.to_i < 2**63 }
    return :unsupported_with_suspended unless params[:with_suspended].nil? || params[:with_suspended].is_a?(String)

    nil
  end

  def account_ids
    Array(params[:id]).map(&:to_i)
  end
end
