# frozen_string_literal: true

module Api::NativeWebClientMetadataRead
  private

  # The block handles the request (returning nil), or returns a stock fallback reason.
  def native_web_client_metadata_read(endpoint, route_keys = [])
    return false unless request.headers['X-Qsql-Native'] == '1'

    ActiveSupport::Notifications.instrument('native.web_client_read', endpoint:) do |event|
      reason = native_web_client_metadata_fallback(route_keys) || yield
      event[:path] = reason ? :fallback : :native
      event[:reason] = reason || :supported
      reason.nil?
    end
  end

  def native_web_client_metadata_fallback(route_keys)
    return :unsupported_method unless request.get?
    return :read_replica if replica_enabled? || ApplicationRecord.current_role != ActiveRecord::Base.current_role
    return :unsupported_params unless request.query_parameters.empty? && (params.keys - (%w(controller action) + route_keys)).empty?

    nil
  end
end
