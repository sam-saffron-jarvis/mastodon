# frozen_string_literal: true

class Api::V1::Accounts::RelationshipsController < Api::BaseController
  before_action -> { doorkeeper_authorize! :read, :'read:follows' }
  before_action :require_user!

  def index
    targets = Relationships::Reads.accounts(account_ids, with_suspended: truthy_param?(:with_suspended))
    accounts = targets.map { |row| AccountRelationshipsPresenter::Target.new(id: row.id, domain: row.domain) }
    presenter = AccountRelationshipsPresenter.new(accounts, current_user.account_id)

    render json: accounts, each_serializer: REST::RelationshipSerializer, relationships: presenter
  end

  private

  def canonical_account_relationships_request?
    return @canonical_account_relationships_request if defined?(@canonical_account_relationships_request)

    @canonical_account_relationships_request = NativeApiAuth.account_relationships_request?(request)
  end

  def account_ids
    Array(params[:id]).filter_map { |id| Account.cast_id(id.to_i) }
  end
end
