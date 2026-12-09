# frozen_string_literal: true

class Api::V1::Timelines::TagController < Api::V1::Timelines::TopicController
  include Api::NativeStatusRead

  before_action -> { authorize_if_got_token! :read, :'read:statuses' }

  PERMITTED_PARAMS = %i(local limit only_media).freeze

  def show
    page = native_status_read(:tag, %w(id local remote only_media any all none)) do |feed|
      feed if params[:id].is_a?(String) && feed.public_feed(topic: true)
    end
    if page
      cache_if_unauthenticated!
      @statuses = page.statuses
      return render json: page.json
    end

    statuses = typed_timeline_members(%w(id local remote only_media any all none), topic: true)
    render_media = !statuses.nil? && default_tag_render?
    unless statuses
      load_tag
      statuses = @tag ? tag_timeline_statuses : []
    end
    cache_if_unauthenticated!
    render_typed_statuses(statuses, render_media:, render_reads: (HomeStatusRenderReads if render_media))
  end

  private

  def default_tag_render?
    @direct_api_auth == true && request.headers['X-Qsql-Native'] != '1' &&
      request.request_parameters.empty? && !request.query_parameters.key?('id') && Tag::HASHTAG_NAME_RE.match?(params[:id])
  end

  def topic_settings_source
    HomeTimelineDatabase
  end

  def load_tag
    @tag = Tag.find_normalized(params[:id])
  end

  def tag_timeline_statuses
    tag_feed.get(
      limit_param(DEFAULT_STATUSES_LIMIT),
      params[:max_id],
      params[:since_id],
      params[:min_id]
    )
  end

  def tag_feed
    TagFeed.new(
      @tag,
      current_account,
      any: params[:any],
      all: params[:all],
      none: params[:none],
      local: truthy_param?(:local),
      remote: truthy_param?(:remote),
      only_media: truthy_param?(:only_media)
    )
  end

  def next_path
    api_v1_timelines_tag_url params[:id], next_path_params
  end

  def prev_path
    api_v1_timelines_tag_url params[:id], prev_path_params
  end
end
