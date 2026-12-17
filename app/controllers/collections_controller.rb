# frozen_string_literal: true

class CollectionsController < ApplicationController
  include WebAppControllerConcern
  include SignatureAuthentication
  include Authorization
  include AccountOwnedConcern

  vary_by -> { public_fetch_mode? ? 'Accept, Accept-Language, Cookie' : 'Accept, Accept-Language, Cookie, Signature' }

  before_action :require_account_signature!, only: :show, if: -> { request.format == :json && authorized_fetch_mode? }
  before_action :set_collection
  before_action :redirect_to_canonical_url

  skip_around_action :set_locale, if: -> { request.format == :json }
  skip_before_action :require_functional!, only: :show, unless: :limited_federation_mode?

  def show
    respond_to do |format|
      format.html do
        expires_in expiration_duration, public: true unless user_signed_in?
      end

      format.json do
        expires_in expiration_duration, public: true if public_fetch_mode?
        render_with_cache json: @collection, content_type: 'application/activity+json', serializer: ActivityPub::FeaturedCollectionSerializer, adapter: ActivityPub::Adapter
      end
    end
  end

  private

  def set_account
    if account_id_param.present?
      @account = Account.find_local_by_id!(account_id_param)
    else
      @collection = Collection.find(params[:id])
      @account = @collection.account
    end
  end

  def set_collection
    @collection ||= Collection.find_owned!(account_id: @account.id, id: params[:id])
    authorize @collection, :show?
  rescue Mastodon::Persistence::RecordNotFound, Mastodon::NotPermittedError
    not_found
  end

  def redirect_to_canonical_url
    redirect_to collection_path(@collection) if request.format.html? && request.path.starts_with?('/ap/')
  end

  def expiration_duration
    recently_updated = @collection.updated_at > 15.minutes.ago
    recently_updated ? 30.seconds : 5.minutes
  end
end
