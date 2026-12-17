# frozen_string_literal: true

class AccountsController < ApplicationController
  PAGE_SIZE     = 20
  PAGE_SIZE_MAX = 200

  include AccountControllerConcern
  include SignatureAuthentication
  include Redisable

  vary_by -> { actors_require_signature? ? 'Accept, Accept-Language, Cookie, Signature' : 'Accept, Accept-Language, Cookie' }

  before_action :require_account_signature!, if: -> { request.format == :json && actors_require_signature? }

  skip_around_action :set_locale, if: -> { [:json, :rss].include?(request.format&.to_sym) }
  skip_before_action :require_functional!, unless: :limited_federation_mode?

  def show
    respond_to do |format|
      format.html do
        expires_in(15.seconds, public: true, stale_while_revalidate: 30.seconds, stale_if_error: 1.hour) unless user_signed_in?

        redirect_to short_account_path(@account) if account_id_param.present? && username_param.blank?
      end

      format.rss do
        expires_in 1.minute, public: true

        limit = params[:limit].present? ? params[:limit].to_i.clamp(0, PAGE_SIZE_MAX) : PAGE_SIZE
        @statuses = rss_statuses(limit)
      end

      format.json do
        expires_in 3.minutes, public: !(actors_require_signature? && signed_request_account.present?)

        record_reach!

        render_with_cache json: @account, content_type: 'application/activity+json', serializer: ActivityPub::ActorSerializer, adapter: ActivityPub::Adapter
      end
    end
  end

  private

  def record_reach!
    AccountReachFilter.record_reach_for(@account.id, signed_request_account&.preferred_inbox_url)
  end

  def rss_statuses(limit)
    parts = []
    binds = { account_id: @account.id, limit: }
    parts << :without_replies unless replies_requested?
    parts << :only_media if media_requested?

    if tag_requested?
      tag = Tag.find_normalized(params[:tag])
      return [] unless tag

      parts << :tagged
      binds[:tag_id] = tag.id
    end

    Status.read do |db|
      AccountProfiles::Queries::RssStatuses.variant(*parts).call(db, **binds)
    end.map { |row| Status.instantiate(row.to_h).preload_account(@account) }
  end

  def username_param
    params[:username]
  end

  def account_id_param
    params[:id]
  end

  def skip_temporary_suspension_response?
    request.format == :json
  end

  def rss_url
    if tag_requested?
      short_account_tag_url(@account, params[:tag], format: 'rss')
    else
      short_account_url(@account, format: 'rss')
    end
  end
  helper_method :rss_url

  def media_requested?
    path_without_format.end_with?('/media') && !tag_requested?
  end

  def replies_requested?
    path_without_format.end_with?('/with_replies') && !tag_requested?
  end

  def tag_requested?
    path_without_format.end_with?(Addressable::URI.parse("/tagged/#{params[:tag]}").normalize)
  end

  def path_without_format
    request.path.split('.').first
  end
end
