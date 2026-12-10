# frozen_string_literal: true

class Api::V2::InstancesController < Api::BaseController
  include Api::NativeWebClientMetadataRead

  skip_before_action :require_authenticated_user!
  skip_around_action :set_locale

  vary_by ''

  # Override `current_user` to avoid reading session cookies unless in limited federation mode
  def current_user
    super if limited_federation_mode?
  end

  def show
    cache_even_if_authenticated!
    direct = @native_instance_bearer
    return render_instance unless direct || request.headers['X-Qsql-Native'] == '1'

    ActiveSupport::Notifications.instrument('native.web_client_read', endpoint: :instance, path: :fallback) do |event|
      fallback = native_web_client_metadata_fallback([])
      event[:reason] = fallback || :response_cache_hit
      render_instance do |presenter|
        next presenter if fallback
        if direct && !NativeInstancePresenter.direct_connection?
          event[:reason] = :unsupported_connection
          next presenter
        end

        candidate = NativeInstancePresenter.new(direct:)
        if direct && !candidate.supports_direct_render?
          event[:reason] = :unsupported_instance_snapshot
          next presenter
        end

        event[:path] = :native
        event[:reason] = :supported
        candidate
      end
    end
  end

  private

  def doorkeeper_token
    return @doorkeeper_token if @native_instance_bearer
    return super if defined?(@doorkeeper_token) || !NativeApiAuth.request_snapshot_present?(request)
    return super unless NativeApiAuth.instance_request?(request) && !limited_federation_mode?

    snapshot = NativeApiAuth.request_snapshot(request, path: request.path_info)
    return super unless snapshot

    @native_instance_bearer = true
    @doorkeeper_token = snapshot.lookup.token
  end

  def track_access_token_last_use(token)
    return super unless @native_instance_bearer && token.resource_owner_id

    NativeApiAuth.track_guarded_last_use(token, request)
  end

  def render_instance
    presenter = InstancePresenter.new
    render_with_cache json: presenter, serializer: REST::InstanceSerializer, root: 'instance' do
      block_given? ? yield(presenter) : presenter
    end
  end
end
