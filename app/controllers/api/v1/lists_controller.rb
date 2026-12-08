# frozen_string_literal: true

class Api::V1::ListsController < Api::BaseController
  include Api::NativeWebClientMetadataRead
  include Api::NativeWriteExperiment

  before_action -> { doorkeeper_authorize! :read, :'read:lists' }, only: [:index, :show]
  before_action -> { doorkeeper_authorize! :write, :'write:lists' }, except: [:index, :show]

  before_action :require_user!
  before_action :set_list, only: :update

  def index
    return if native_web_client_metadata_read(:lists) { render_native_lists }

    @lists = List.where(account: current_account).all
    render json: @lists, each_serializer: REST::ListSerializer
  end

  def show
    set_list unless native_web_client_metadata_read(:list_show, %w(id)) { load_native_list }
    raise ActiveRecord::RecordNotFound unless @list

    render json: @list, serializer: REST::ListSerializer
  end

  def create
    attributes = list_params
    @list = native_write(:list_create) { NativeListWrite.new(current_account).create(attributes) }
    @list ||= List.create!(attributes.merge(account: current_account))
    render json: @list, serializer: REST::ListSerializer
  end

  def update
    attributes = list_params
    updated_list = native_write(:list_update) { NativeListWrite.new(current_account).update(@list, attributes) }
    if updated_list
      @list = updated_list
    else
      @list.update!(attributes)
    end
    render json: @list, serializer: REST::ListSerializer
  end

  def destroy
    unless native_write(:list_delete) { NativeListWrite.new(current_account).delete(params[:id]) }
      set_list
      @list.destroy!
    end
    render_empty
  end

  private

  def render_native_lists
    rows = Qsql.with { |db| NativeListQueries::Owned.call(db, account_id: current_user.account_id) }
    render json: rows.map { |row| List.instantiate(row.to_h.stringify_keys) }, each_serializer: REST::ListSerializer
    nil
  end

  def load_native_list
    id = params[:id]
    return :unsupported_list_id unless id.is_a?(String) && id.match?(/\A-?\d{1,19}\z/) && id.to_i.between?(-(2**63), (2**63) - 1)

    row = Qsql.with { |db| NativeListQueries::OwnedById.call(db, account_id: current_user.account_id, id: id.to_i) }
    @list = List.instantiate(row.to_h.stringify_keys) if row
    nil
  end

  def set_list
    @list = List.where(account: current_account).find(params[:id])
  end

  def list_params
    params.permit(:title, :replies_policy, :exclusive)
  end
end
