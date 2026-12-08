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
    return render_instance unless request.headers['X-Qsql-Native'] == '1'

    ActiveSupport::Notifications.instrument('native.web_client_read', endpoint: :instance, path: :fallback) do |event|
      fallback = native_web_client_metadata_fallback([])
      event[:reason] = fallback || :response_cache_hit
      render_instance do |presenter|
        next presenter if fallback

        NativeInstancePresenter.new.tap do
          event[:path] = :native
          event[:reason] = :supported
        end
      end
    end
  end

  private

  def render_instance
    presenter = InstancePresenter.new
    render_with_cache json: presenter, serializer: REST::InstanceSerializer, root: 'instance' do
      block_given? ? yield(presenter) : presenter
    end
  end
end
