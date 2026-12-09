# frozen_string_literal: true

class Api::V1::Timelines::BaseController < Api::BaseController
  after_action :insert_pagination_headers, unless: -> { @statuses.empty? }

  private

  def typed_timeline_members(allowed_params, topic: false)
    return unless native_status_read_supported?(allowed_params, allow_replica: true)
    return if topic && !params[:id].is_a?(String)

    feed = NativeTimeline::FeedPage.new(current_account, limit: limit_param(DEFAULT_STATUSES_LIMIT), params:)
    feed.public_status_rows(topic:).map { |row| Status.instantiate(row.to_h.stringify_keys) }
  end

  def render_typed_statuses(statuses, render_media: false, render_reads: nil)
    @statuses = HomeStatusPage.preload_quote_targets(HomeStatusPage.preload(statuses, render_media:))
    relationships = StatusRelationshipsPresenter.new(@statuses, current_user&.account_id, batch_flags: true)
    HomeStatusPage.preload_render_quote_accounts(@statuses, render_media:)

    render json: @statuses, each_serializer: REST::StatusSerializer, relationships:, home_status_page: true,
           home_render_media: render_media, emoji_read_source: render_reads, follow_read_source: render_reads,
           everyone_role_loader: -> { @timeline_everyone_role ||= NativeApiAuth.everyone_role }
  end

  def pagination_collection
    @statuses
  end

  def next_path_params
    permitted_params.merge(max_id: pagination_max_id)
  end

  def prev_path_params
    permitted_params.merge(min_id: pagination_since_id)
  end

  def permitted_params
    params
      .slice(*self.class::PERMITTED_PARAMS)
      .permit(*self.class::PERMITTED_PARAMS)
  end
end
