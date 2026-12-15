# frozen_string_literal: true

class ActivityPub::QuoteAuthorizationsController < ActivityPub::BaseController
  include Authorization

  vary_by -> { 'Signature' if authorized_fetch_mode? }

  before_action :require_account_signature!, if: :authorized_fetch_mode?
  before_action :set_quote_authorization

  def show
    expires_in 30.seconds, public: true if @quote.quoted_status.distributable? && public_fetch_mode?
    render json: @quote, serializer: ActivityPub::QuoteAuthorizationSerializer, adapter: ActivityPub::Adapter, content_type: 'application/activity+json'
  end

  private

  def pundit_user
    signed_request_account
  end

  def set_quote_authorization
    @quote = Quotes::Read.accepted_authorization!(params[:id], quoted_account_id: @account.id)
    return not_found unless @quote.status.present? && @quote.quoted_status.present?

    authorize @quote.quoted_status, :show?
  rescue Mastodon::Persistence::RecordNotFound, Mastodon::NotPermittedError
    not_found
  end
end
