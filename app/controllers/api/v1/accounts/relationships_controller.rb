# frozen_string_literal: true

class Api::V1::Accounts::RelationshipsController < Api::BaseController
  before_action -> { doorkeeper_authorize! :read, :'read:follows' }
  before_action :require_user!

  def index
    direct = @direct_api_auth && NativeApiAuth.account_relationships_connection?
    result = native_relationships(direct:) if direct || request.get_header('HTTP_X_QSQL_NATIVE') == '1'
    accounts, presenter = result || stock_relationships

    render json: accounts, each_serializer: REST::RelationshipSerializer, relationships: presenter
  end

  private

  def canonical_account_relationships_request?
    return @canonical_account_relationships_request if defined?(@canonical_account_relationships_request)

    @canonical_account_relationships_request = NativeApiAuth.account_relationships_request?(request)
  end

  def stock_relationships
    ids = account_ids.filter_map { |id| Account.cast_id(id) }
    query = AccountQueries::RelationshipTargets
    query = query.variant(:without_suspended) unless truthy_param?(:with_suspended)
    rows = Account.read { |db| query.call(db, ids:) }
    accounts = rows.map { |row| Account.instantiate(row.to_h) }
    [accounts, AccountRelationshipsPresenter.new(accounts, current_user.account_id)]
  end

  def native_relationships(direct:)
    ActiveSupport::Notifications.instrument('native.polled_read', endpoint: :relationships) do |event|
      reason = relationships_fallback
      event[:path] = reason ? :fallback : :native
      event[:reason] = reason || :supported
      next if reason

      accounts = NativeAccountRelationshipsPresenter.targets(account_ids, with_suspended: truthy_param?(:with_suspended), direct:)
      [accounts, NativeAccountRelationshipsPresenter.new(accounts, current_user.account_id, direct:)]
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
