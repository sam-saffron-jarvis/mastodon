# frozen_string_literal: true

class Api::V1::FollowedTagsController < Api::BaseController
  include Api::NativeWebClientMetadataRead

  TAGS_LIMIT = 100

  before_action -> { doorkeeper_authorize! :follow, :read, :'read:follows' }
  before_action :require_user!

  after_action :insert_pagination_headers

  def index
    return if native_web_client_metadata_read(:followed_tags) { render_native_followed_tags }

    set_results
    tags = @results.map(&:tag)
    render json: tags, each_serializer: REST::TagSerializer, relationships: TagRelationshipsPresenter.new(tags, current_user.account_id)
  end

  private

  def render_native_followed_tags
    result = NativeFollowedTags.load(current_user.account_id, TAGS_LIMIT)
    @results = result.follows
    render json: @results.map(&:tag), each_serializer: REST::TagSerializer, relationships: result.relationships
    nil
  end

  def set_results
    @results = TagFollow.where(account: current_account).joins(:tag).eager_load(:tag).to_a_paginated_by_id(
      limit_param(TAGS_LIMIT),
      params_slice(:max_id, :since_id, :min_id)
    )
  end

  def next_path
    api_v1_followed_tags_url pagination_params(max_id: pagination_max_id) if records_continue?
  end

  def prev_path
    api_v1_followed_tags_url pagination_params(since_id: pagination_since_id) unless @results.empty?
  end

  def pagination_collection
    @results
  end

  def records_continue?
    @results.size == limit_param(TAGS_LIMIT)
  end
end
