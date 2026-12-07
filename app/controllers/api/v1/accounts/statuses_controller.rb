# frozen_string_literal: true

class Api::V1::Accounts::StatusesController < Api::V1::Accounts::BaseController
  before_action -> { authorize_if_got_token! :read, :'read:statuses' }
  before_action :set_account

  after_action :insert_pagination_headers

  def index
    cache_if_unauthenticated!
    if @native_account_statuses
      @statuses = @native_account_statuses.statuses
      return render json: @native_account_statuses.json
    end

    @statuses = load_statuses
    render json: @statuses, each_serializer: REST::StatusSerializer, relationships: StatusRelationshipsPresenter.new(@statuses, current_user&.account_id)
  end

  private

  def set_account
    if native_account_statuses?
      native = NativeAccountStatuses.new(params[:account_id].to_i, current_account, limit: limit_param(DEFAULT_STATUSES_LIMIT), params: params)
      case native.load
      when :missing then raise ActiveRecord::RecordNotFound
      when :loaded then return @native_account_statuses = native
      end
    end

    super
  end

  def native_account_statuses?
    return false unless request.headers['X-Qsql-Native'] == '1'
    return false if replica_enabled? || request.query_parameters.key?('account_id')
    return false unless (params.keys - %w(controller action account_id limit max_id since_id min_id) - AccountStatusesFilter::KEYS.map(&:to_s)).empty?

    id = params[:account_id]
    return false unless id.is_a?(String) && id.match?(/\A(?:0|[1-9]\d{0,18})\z/) && id.to_i < (2**63)
    return false unless %i(limit max_id since_id min_id).all? { |key| native_integer?(params[key]) }
    return false if limit_param(DEFAULT_STATUSES_LIMIT).zero?

    return false unless AccountStatusesFilter::KEYS.all? { |key| params[key].nil? || params[key].is_a?(String) }

    !pinned_with_status_filter?
  end

  def pinned_with_status_filter?
    # Merging a Status scope after pinned_scope replaces its pin-time order.
    return false unless params[:pinned]

    boolean = ActiveModel::Type::Boolean.new
    return false unless boolean.cast(params[:pinned])

    params[:tagged].present? || %i(only_media exclude_replies exclude_reblogs).any? { |key| boolean.cast(params[key]) }
  end

  def native_integer?(value)
    value.nil? || (value.is_a?(String) && value.match?(/\A-?\d{1,19}\z/) && value.to_i.between?(-(2**63), (2**63) - 1))
  end

  def load_statuses
    @account.unavailable? ? [] : preloaded_account_statuses
  end

  def preloaded_account_statuses
    preload_collection_paginated_by_id(
      AccountStatusesFilter.new(@account, current_account, params).results,
      Status,
      limit_param(DEFAULT_STATUSES_LIMIT),
      params_slice(:max_id, :since_id, :min_id)
    )
  end

  def pagination_params(core_params)
    params.slice(:limit, *AccountStatusesFilter::KEYS).permit(:limit, *AccountStatusesFilter::KEYS).merge(core_params)
  end

  def next_path
    api_v1_account_statuses_url pagination_params(max_id: pagination_max_id) if records_continue?
  end

  def prev_path
    api_v1_account_statuses_url pagination_params(min_id: pagination_since_id) unless @statuses.empty?
  end

  def records_continue?
    @statuses.size == limit_param(DEFAULT_STATUSES_LIMIT)
  end

  def pagination_collection
    @statuses
  end
end
