# frozen_string_literal: true

class Announcements::AdminPage < Data.define(:records, :published_count)
  FILTERS = %i(published unpublished).freeze

  def self.load(filters:, number:)
    selected = filters.to_h.select { |_key, value| value.present? }.keys.map(&:to_sym)
    raise Mastodon::InvalidParameterError, 'Unknown announcement filter' unless (selected - FILTERS).empty?

    limit = Kaminari.config.default_per_page
    offset = ([number.to_i, 1].max - 1) * limit
    totals, rows = Announcement.read do |db|
      [Announcements::Queries::AdminTotals.call(db), Announcements::Queries::AdminPage.variant(*selected).call(db, limit:, offset:)]
    end

    total = case selected
            when [] then totals.total
            when [:published] then totals.live
            when [:unpublished] then totals.total - totals.live
            else 0 # Mutually exclusive filters.
            end
    records = rows.map { |row| Announcement.from_row(row) }
    new(Kaminari.paginate_array(records, total_count: total, limit:, offset:), totals.live)
  end
end
