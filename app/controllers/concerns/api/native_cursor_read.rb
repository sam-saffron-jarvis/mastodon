# frozen_string_literal: true

module Api::NativeCursorRead
  private

  def native_cursor_fallback(cursors)
    return :unsupported_method unless request.get?
    return :read_replica if replica_enabled? || ApplicationRecord.current_role != ActiveRecord::Base.current_role
    return :unsupported_params unless (params.keys - (%w(controller action format limit) + cursors)).empty?
    return :unsupported_params unless [nil, 'json'].include?(params[:format])
    return :unsupported_params unless params[:limit].nil? || native_cursor_integer?(params[:limit])
    return :unsupported_params unless cursors.all? { |key| params[key].nil? || native_cursor_id?(params[key]) }

    nil
  end

  def native_cursor_integer?(value)
    value.is_a?(String) && value.match?(/\A-?\d{1,19}\z/)
  end

  def native_cursor_id?(value)
    native_cursor_integer?(value) && value.to_i.between?(-(2**63), (2**63) - 1)
  end
end
