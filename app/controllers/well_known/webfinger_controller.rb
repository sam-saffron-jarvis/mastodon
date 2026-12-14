# frozen_string_literal: true

module WellKnown
  class WebfingerController < ActionController::Base # rubocop:disable Rails/ApplicationController
    include RoutingHelper

    before_action :set_account
    before_action :check_account_suspension

    rescue_from Mastodon::Persistence::RecordNotFound, with: :not_found
    rescue_from ActionController::ParameterMissing, WebfingerResource::InvalidRequest, with: :bad_request

    def show
      expires_in 3.days, public: true
      render json: @account, serializer: WebfingerSerializer, content_type: 'application/jrd+json'
    end

    private

    def set_account
      resource = resource_param
      @account = if NativeFederationRead.enabled?(request, :webfinger, params)
                   WebfingerResource.new(resource) do |value, username:|
                     row = NativeFederationRead.instrument(:webfinger) { NativeFederationRead.local_actor(value, username:) }
                     raise Mastodon::Persistence::RecordNotFound if row == :missing

                     row
                   end.account
                 else
                   WebfingerResource.new(resource).account
                 end
    end

    def resource_param
      params.require(:resource)
    end

    def check_account_suspension
      gone if @account.permanently_unavailable?
    end

    def gone
      expires_in(3.minutes, public: true)
      head 410
    end

    def bad_request
      expires_in(3.minutes, public: true)
      head 400
    end

    def not_found
      expires_in(3.minutes, public: true)
      head 404
    end
  end
end
