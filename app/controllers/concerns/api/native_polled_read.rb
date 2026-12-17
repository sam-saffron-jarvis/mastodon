# frozen_string_literal: true

module Api::NativePolledRead
  private

  def native_polled_read(endpoint, keys)
    return unless request.headers['X-Qsql-Native'] == '1'

    ActiveSupport::Notifications.instrument('native.polled_read', endpoint:) do |event|
      result = yield if !replica_enabled? && (params.keys - (%w(controller action format) + keys)).empty? && [nil, 'json'].include?(params[:format])
      event[:path] = result.nil? ? :fallback : :native
      result
    end
  end
end
