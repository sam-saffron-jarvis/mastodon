# frozen_string_literal: true

class Api::V1::FollowedTagsController < Api::BaseController
  TAGS_LIMIT = 100

  before_action -> { doorkeeper_authorize! :follow, :read, :'read:follows' }
  before_action :require_user!
  before_action :set_results

  after_action :insert_pagination_headers

  def index
    render json: @tags, each_serializer: REST::TagSerializer, relationships: @relationships
  end

  private

  def set_results
    account = current_account
    cursors = params_slice(:max_id, :since_id, :min_id).to_h.symbolize_keys

    Qsql.with do |db|
      @results = TagFollows.page_for(account, limit: limit_param(TAGS_LIMIT), db:, **cursors)
      @tags = @results.map(&:tag)
      # An unfollow may commit between the page and relationship reads.
      @relationships = TagRelationshipsPresenter.new(@tags, account.id, db:)
    end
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
