# frozen_string_literal: true

module Api::NativeAdminDomainRead
  include Api::NativeCursorRead

  CURSORS = %w(max_id since_id min_id).freeze

  private

  def native_admin_domain_page(endpoint, query, limit, **binds)
    return unless request.headers['X-Qsql-Native'] == '1'

    ActiveSupport::Notifications.instrument('native.web_client_read', endpoint:) do |event|
      reason = native_cursor_fallback(CURSORS)
      reason ||= :unsupported_limit unless limit.positive?
      if reason
        event[:path] = :fallback
        event[:reason] = reason
        next
      end

      parts = []
      args = binds.merge(limit:)
      if params[:max_id]
        parts << :before
        args[:max_id] = params[:max_id].to_i
      end
      forward = params[:min_id].present?
      if forward
        parts << :forward
        args[:min_id] = params[:min_id].to_i
      else
        parts << :backward
        if params[:since_id]
          parts << :since
          args[:since_id] = params[:since_id].to_i
        end
      end

      rows = Qsql.with { |db| query.variant(*parts).call(db, **args) }
      event[:path] = :native
      event[:reason] = :supported
      forward ? rows.reverse : rows
    end
  end

  def native_admin_domain_allow_json(row)
    { id: row.id.to_s, domain: row.domain, created_at: row.created_at }
  end
end
