# frozen_string_literal: true

class Api::V1::Statuses::BookmarksController < Api::V1::Statuses::BaseController
  before_action -> { doorkeeper_authorize! :write, :'write:bookmarks' }
  before_action :require_user!
  skip_before_action :set_status, only: [:destroy]

  def create
    BookmarkRepository.create_or_find!(account: current_account, status: @status)
    # The boost and nested original share a single relationship lookup after
    # the write. A legacy bookmark on the boost may not cover its original.
    render json: @status, serializer: REST::StatusSerializer, bookmark_flags: (@status.reblog? ? {} : nil)
  end

  def destroy
    account = current_account
    bookmark = BookmarkRepository.find(account_id: account.id, status_id: params[:status_id])
    if bookmark
      @status = bookmark.status
      raise Mastodon::Persistence::RecordNotFound unless @status

      BookmarkRepository.destroy(bookmark, account:, status: @status)
    else
      @status = Status.find(params[:status_id])
      authorize @status, :show?
    end

    render json: @status, serializer: REST::StatusSerializer, relationships: StatusRelationshipsPresenter.new([@status], account.id, bookmarks_map: { @status.id => false })
  rescue Mastodon::Persistence::RecordNotFound, Mastodon::NotPermittedError
    not_found
  end
end
