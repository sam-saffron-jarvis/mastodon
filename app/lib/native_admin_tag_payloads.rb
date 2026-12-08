# frozen_string_literal: true

module NativeAdminTagPayloads
  module_function

  def build(rows, account_id, url_for_tag)
    default_trendable = Setting.trendable_by_default if rows.any? { |row| row.trendable.nil? }
    histories = NativeAdminRestrictionPayloads.histories('tags', rows)

    rows.zip(histories).map do |row, history|
      payload = { id: row.id.to_s, name: row.display_name || row.name, url: url_for_tag.call(row.name), history: }
      if account_id
        payload[:following] = row.following
        payload[:featuring] = row.featuring
      end
      payload.merge!(trendable: row.trendable.nil? ? default_trendable : row.trendable,
                     usable: row.usable != false, requires_review: row.reviewed_at.nil?, listable: row.listable != false)
    end
  end
end
