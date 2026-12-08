# frozen_string_literal: true

class Api::V1::Statuses::BookmarksController < Api::V1::Statuses::BaseController
  include Api::NativeWriteExperiment

  before_action -> { doorkeeper_authorize! :write, :'write:bookmarks' }
  before_action :require_user!
  skip_before_action :set_status, only: [:destroy]

  def create
    existing = native_write(:status_bookmark) do
      if native_bookmark_shape? && !@status.reblog?
        Qsql.with { |db| NativeBookmarkWriteQueries::Exists.call(db, account_id: current_account.id, status_id: @status.id) }
      end
    end
    # A missing row still needs Bookmark's validations and Chewy callbacks.
    current_account.bookmarks.find_or_create_by!(account: current_account, status: @status) unless existing
    render json: @status, serializer: REST::StatusSerializer
  end

  def destroy
    bookmark = current_account.bookmarks.find_by(status_id: params[:status_id])

    if bookmark
      @status = bookmark.status
    else
      @status = Status.find(params[:status_id])
      authorize @status, :show?
    end

    deleted = native_write(:status_unbookmark) do
      # Self-unbookmarks can rewind the cleanup cursor; indexed installs also
      # need the model's destroy callback. Keep both paths on the model.
      if bookmark && native_bookmark_shape? && @status.account_id != current_account.id && !Chewy.enabled?
        Qsql.with { |db| NativeBookmarkWriteQueries::Delete.call(db, id: bookmark.id) }
      end
    end
    bookmark&.destroy! unless deleted

    render json: @status, serializer: REST::StatusSerializer, relationships: StatusRelationshipsPresenter.new([@status], current_account.id, bookmarks_map: { @status.id => false })
  rescue ActiveRecord::RecordNotFound, Mastodon::NotPermittedError
    not_found
  end

  private

  def native_bookmark_shape?
    params[:status_id] == @status.id.to_s && [nil, 'json'].include?(params[:format]) &&
      request.query_parameters.empty? && request.request_parameters.empty?
  end
end
