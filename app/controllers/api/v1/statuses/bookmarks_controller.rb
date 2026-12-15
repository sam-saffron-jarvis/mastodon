# frozen_string_literal: true

class Api::V1::Statuses::BookmarksController < Api::V1::Statuses::BaseController
  before_action -> { doorkeeper_authorize! :write, :'write:bookmarks' }
  before_action :require_user!
  skip_before_action :set_status, only: [:destroy]

  def create
    if @native_bookmark && native_bookmark_creation? && @native_bookmark.supported_render?
      BookmarkRepository.create_or_find!(account: current_account, status: @status, standalone: true)
      return render json: @status, serializer: REST::StatusSerializer, **@native_bookmark.response_options
    end

    BookmarkRepository.create_or_find!(account: current_account, status: @status)
    # Both the boost and its nested original ask for the same relationship.
    # Memoize only while rendering, after the write and any callbacks finished.
    render json: @status, serializer: REST::StatusSerializer, bookmark_flags: (@status.reblog? ? {} : nil)
  end

  def destroy
    account = current_account
    native = @native_bookmark_auth && account.instance_of?(Account) && account.local? && NativeUnbookmarkReads.request?(request)
    lookup = NativeUnbookmarkReads.find_bookmark(account.id, params[:status_id]) if native
    bookmark = lookup ? lookup.first : BookmarkRepository.find(account_id: account.id, status_id: params[:status_id])

    if bookmark
      NativeUnbookmarkReads.preload_status(bookmark) if native
      @status = bookmark.status
      raise Mastodon::Persistence::RecordNotFound unless @status
    else
      @status = Status.find(params[:status_id])
      authorize @status, :show?
    end

    BookmarkRepository.destroy(bookmark, account:, status: @status, standalone: native) if bookmark

    render json: @status, serializer: REST::StatusSerializer, relationships: StatusRelationshipsPresenter.new([@status], account.id, bookmarks_map: { @status.id => false })
  rescue Mastodon::Persistence::RecordNotFound, Mastodon::NotPermittedError
    not_found
  end

  private

  def doorkeeper_token
    return @doorkeeper_token if @bookmark_request_snapshot
    return super if defined?(@bookmark_request_snapshot)

    @bookmark_request_snapshot = false
    case action_name
    when 'create'
      return super unless NativeApiAuth.bookmark_creation_request?(request)
    when 'destroy'
      return super unless NativeApiAuth.request_snapshot_present?(request) && NativeUnbookmarkReads.request?(request)

      path = request.path_info
    else
      return super
    end

    snapshot = NativeApiAuth.request_snapshot(request, path:)
    return super unless snapshot

    # A verified cache hit can also mean a missing bearer. Preserve its nil
    # through later callbacks; do not treat it as a reason to read again.
    @bookmark_request_snapshot = true
    @doorkeeper_token = snapshot.lookup(status_create: false).token
  end

  def find_bearer_owner(token)
    return super unless @bookmark_request_snapshot

    owner = NativeApiAuth.bookmark_owner(token)
    return super unless owner

    @native_bookmark_auth = true
    owner
  end

  def native_bookmark_creation?
    @native_bookmark_auth && NativeApiAuth.bookmark_creation_request?(request) &&
      HomeTimelineDatabase.status_creation_reader_available?(ApplicationRecord)
  end

  def set_status
    return super unless native_bookmark_creation?

    candidate = NativeBookmarkCreation.load(params[:status_id], current_account)
    return super unless candidate

    @status = candidate.status
    # An unsupported row still goes through stock policy, using the status
    # already selected at this callback. Do not replace it with a later read.
    return authorize(@status, :show?) unless candidate.supported_root?

    authorize @status, :show?, policy_class: NativeBookmarkCreation::ShowPolicy
    @native_bookmark = candidate
  rescue Mastodon::Persistence::RecordNotFound, Mastodon::NotPermittedError
    not_found
  end

  def track_access_token_last_use(token)
    return super unless @native_bookmark_auth

    NativeApiAuth.track_status_create_last_use(token, request)
  end
end
