# frozen_string_literal: true

class Api::V1::Statuses::BookmarksController < Api::V1::Statuses::BaseController
  before_action -> { doorkeeper_authorize! :write, :'write:bookmarks' }
  before_action :require_user!
  skip_before_action :set_status, only: [:destroy]

  def create
    BookmarkRepository.create_or_find!(account: current_account, status: @status)
    # Both the boost and its nested original ask for the same relationship.
    # Memoize only while rendering, after the write and any callbacks finished.
    render json: @status, serializer: REST::StatusSerializer, bookmark_flags: (@status.reblog? ? {} : nil)
  end

  def destroy
    bookmark = BookmarkRepository.find(account_id: current_account.id, status_id: params[:status_id])

    if bookmark
      @status = bookmark.status
    else
      @status = Status.find(params[:status_id])
      authorize @status, :show?
    end

    BookmarkRepository.destroy(bookmark, account: current_account) if bookmark

    render json: @status, serializer: REST::StatusSerializer, relationships: StatusRelationshipsPresenter.new([@status], current_account.id, bookmarks_map: { @status.id => false })
  rescue ActiveRecord::RecordNotFound, Mastodon::NotPermittedError
    not_found
  end
end
