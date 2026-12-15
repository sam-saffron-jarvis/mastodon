# frozen_string_literal: true

class ActivityPub::FeaturedCollectionsController < ApplicationController
  include SignatureAuthentication
  include Authorization
  include AccountOwnedConcern

  PER_PAGE = 5

  vary_by -> { public_fetch_mode? ? 'Accept, Accept-Language, Cookie' : 'Accept, Accept-Language, Cookie, Signature' }

  before_action :require_account_signature!, if: -> { authorized_fetch_mode? }
  before_action :set_collections

  skip_around_action :set_locale
  skip_before_action :require_functional!, unless: :limited_federation_mode?

  def index
    respond_to do |format|
      format.json do
        expires_in(page_requested? ? 0 : 3.minutes, public: public_fetch_mode?)

        render json: collection_presenter,
               serializer: ActivityPub::CollectionSerializer,
               adapter: ActivityPub::Adapter,
               content_type: 'application/activity+json'
      end
    end
  end

  private

  def set_collections
    authorize @account, :index_collections?
    @total = Collection.owned_count(@account.id)
    return unless page_requested?

    offset = ([params[:page].to_i, 1].max - 1) * PER_PAGE
    rows = Collection.read { |db| Admin::CollectionQueries::Page.call(db, account_id: @account.id, limit: PER_PAGE, offset:) }
    records = rows.map { |row| Collection.instantiate(row.to_h).preload_account(@account) }
    @collections = Kaminari.paginate_array(records, limit: PER_PAGE, offset:, total_count: @total)
  rescue Mastodon::NotPermittedError
    not_found
  end

  def page_requested?
    params[:page].present?
  end

  def next_page_url
    ap_account_featured_collections_url(@account.id, page: @collections.next_page) if @collections.respond_to?(:next_page)
  end

  def prev_page_url
    ap_account_featured_collections_url(@account.id, page: @collections.prev_page) if @collections.respond_to?(:prev_page)
  end

  def collection_presenter
    if page_requested?
      ActivityPub::CollectionPresenter.new(
        id: ap_account_featured_collections_url(@account.id, page: params.fetch(:page, 1)),
        type: :unordered,
        size: @total,
        items: @collections,
        part_of: ap_account_featured_collections_url(@account.id),
        next: next_page_url,
        prev: prev_page_url
      )
    else
      ActivityPub::CollectionPresenter.new(
        id: ap_account_featured_collections_url(@account.id),
        type: :unordered,
        size: @total,
        first: ap_account_featured_collections_url(@account.id, page: 1)
      )
    end
  end
end
