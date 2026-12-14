# frozen_string_literal: true

class StatusesController < ApplicationController
  include WebAppControllerConcern
  include SignatureAuthentication
  include Authorization
  include AccountOwnedConcern
  include NativeFederationAccount

  vary_by -> { public_fetch_mode? ? 'Accept, Accept-Language, Cookie' : 'Accept, Accept-Language, Cookie, Signature' }

  before_action :require_account_signature!, only: [:show, :activity], if: -> { request.format == :json && authorized_fetch_mode? }
  before_action :set_status
  before_action :redirect_to_original, only: :show
  before_action :verify_embed_allowed, only: :embed

  after_action :set_link_headers

  skip_around_action :set_locale, if: -> { request.format == :json }
  skip_before_action :require_functional!, only: [:show, :embed], unless: :limited_federation_mode?

  content_security_policy only: :embed do |policy|
    policy.frame_ancestors(false)
  end

  def show
    respond_to do |format|
      format.html do
        expires_in 10.seconds, public: true if current_account.nil?

        redirect_to short_account_status_path(@account, @status) if account_id_param.present? && username_param.blank?
      end

      format.json do
        expires_in @status.quote&.pending? ? 5.seconds : 3.minutes, public: true if @status.distributable? && public_fetch_mode?
        render_with_cache json: @status, content_type: 'application/activity+json', serializer: ActivityPub::NoteSerializer, adapter: ActivityPub::Adapter
      end
    end
  end

  def activity
    expires_in 3.minutes, public: @status.distributable? && public_fetch_mode?
    render_with_cache json: @status, content_type: 'application/activity+json', serializer: activity_serializer, adapter: ActivityPub::Adapter
  end

  def embed
    expires_in 180, public: true
    response.headers.delete('X-Frame-Options')

    render layout: 'embedded'
  end

  private

  def set_account
    return super unless %w(show activity).include?(action_name)

    @account = federation_account(:status_actor, username_param, account_id_param) || super
  end

  def verify_embed_allowed
    not_found if @status.hidden? || @status.reblog?
  end

  def set_link_headers
    response.headers['Link'] = LinkHeader.new(
      [[ActivityPub::TagManager.instance.uri_for(@status), [%w(rel alternate), %w(type application/activity+json)]]]
    ).to_s
  end

  def set_status
    loaded = if %w(show activity).include?(action_name) && NativeFederationRead.enabled?(request, :status, params)
               NativeFederationRead.instrument(:status) { NativeFederationRead.status(params[:id], @account) }
             end
    return not_found if loaded == :missing

    @status = loaded || (Status.find_by(id: params[:id], account_id: @account.id) || raise(Mastodon::Persistence::RecordNotFound))
    authorize @status, :show?
  rescue Mastodon::Persistence::RecordNotFound, Mastodon::NotPermittedError
    not_found
  end

  def redirect_to_original
    redirect_to(ActivityPub::TagManager.instance.url_for(@status.reblog), allow_other_host: true) if @status.reblog?
  end

  def activity_serializer
    @status.reblog? ? ActivityPub::AnnounceNoteSerializer : ActivityPub::CreateNoteSerializer
  end
end
