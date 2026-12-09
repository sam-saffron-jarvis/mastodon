# frozen_string_literal: true

module Api::NativeStatusRead
  private

  def native_status_read(endpoint, allowed_params = [], &load)
    return unless request.headers['X-Qsql-Native'] == '1'

    ActiveSupport::Notifications.instrument('native.status_read', endpoint:) do |event|
      if native_status_read_supported?(allowed_params)
        result = load.call(NativeTimeline::FeedPage.new(current_account, limit: limit_param(self.class::DEFAULT_STATUSES_LIMIT), params:))
        event[:path] = result ? :native : :fallback
        result
      else
        event[:path] = :fallback
        nil
      end
    end
  end

  def native_status_read_supported?(allowed, allow_replica: false)
    return false if (!allow_replica && replica_enabled?) || !(params.keys - (%w(controller action format limit min_id since_id max_id) + allowed)).empty?
    return false unless params[:format].nil? || params[:format] == 'json'
    return false unless %i(min_id since_id max_id).all? { |key| params[key].nil? || native_status_read_integer?(params[key]) }
    return false unless params[:limit].nil? || (params[:limit].is_a?(String) && params[:limit].match?(/\A-?\d{1,19}\z/))

    allowed.all? do |key|
      value = params[key]
      if %w(any all none).include?(key)
        value.nil? || Array(value).all? { |element| element.is_a?(String) && element.bytesize <= 512 }
      else
        value.nil? || (value.is_a?(String) && value.bytesize <= 512)
      end
    end
  end

  def native_status_read_integer?(value)
    value.is_a?(String) && value.match?(/\A-?\d{1,19}\z/) && value.to_i.between?(-(2**63), (2**63) - 1)
  end

  def native_status_read_id
    value = params[:id]
    value.to_i if native_status_read_integer?(value) && value.match?(/\A[1-9]\d*\z/)
  end
end
