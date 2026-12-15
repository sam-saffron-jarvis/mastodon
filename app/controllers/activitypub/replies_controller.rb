# frozen_string_literal: true

class ActivityPub::RepliesController < ActivityPub::BaseController
  include Authorization

  DESCENDANTS_LIMIT = 60

  vary_by -> { 'Signature' if authorized_fetch_mode? }

  before_action :require_account_signature!, if: :authorized_fetch_mode?
  before_action :set_status
  before_action :set_replies

  def index
    expires_in 0, public: @status.distributable? && public_fetch_mode?
    render json: replies_collection_presenter, serializer: ActivityPub::CollectionSerializer, adapter: ActivityPub::Adapter, content_type: 'application/activity+json', skip_activities: true
  end

  private

  def pundit_user
    signed_request_account
  end

  def set_status
    @status = Status.find_by(id: params[:status_id], account_id: @account.id) || raise(Mastodon::Persistence::RecordNotFound)
    @status.preload_account(@account)
    authorize @status, :show?
  rescue Mastodon::Persistence::RecordNotFound, Mastodon::NotPermittedError
    not_found
  end

  def set_replies
    parts = [only_other_accounts? ? :other_replies : :self_replies]
    binds = { status_id: @status.id, account_id: @account.id, limit: DESCENDANTS_LIMIT }
    if params[:min_id].present?
      parts << :min_id
      binds[:min_id] = params[:min_id].to_i
    end

    @replies = Status.read do |db|
      FederationReplies::Queries::Page.variant(*parts).call(db, **binds)
    end.map do |row|
      Status.instantiate(row.to_h).tap do |reply|
        reply.preload_account(@account) if reply.account_id == @account.id
      end
    end
  end

  def replies_collection_presenter
    page = ActivityPub::CollectionPresenter.new(
      id: ActivityPub::TagManager.instance.replies_uri_for(@status, page_params),
      type: :unordered,
      part_of: account_status_replies_url(@account, @status),
      next: next_page,
      items: @replies.map { |status| status.local? ? status : status.uri }
    )

    return page if page_requested?

    ActivityPub::CollectionPresenter.new(
      id: ActivityPub::TagManager.instance.replies_uri_for(@status),
      type: :unordered,
      first: page
    )
  end

  def page_requested?
    truthy_param?(:page)
  end

  def only_other_accounts?
    truthy_param?(:only_other_accounts)
  end

  def next_page
    if only_other_accounts?
      # Only consider remote accounts
      return nil if @replies.size < DESCENDANTS_LIMIT

      ActivityPub::TagManager.instance.replies_uri_for(
        @status,
        page: true,
        min_id: @replies&.last&.id,
        only_other_accounts: true
      )
    else
      # Stay on self-replies until the current page is exhausted.
      next_only_other_accounts = @replies.size < DESCENDANTS_LIMIT

      ActivityPub::TagManager.instance.replies_uri_for(
        @status,
        page: true,
        min_id: next_only_other_accounts ? nil : @replies&.last&.id,
        only_other_accounts: next_only_other_accounts
      )
    end
  end

  def page_params
    params_slice(:only_other_accounts, :min_id).merge(page: true)
  end
end
