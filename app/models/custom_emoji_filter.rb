# frozen_string_literal: true

class CustomEmojiFilter
  KEYS = %i(local remote by_domain shortcode).freeze

  def initialize(params)
    @params = params
  end

  def page(number, limit: CustomEmoji.default_per_page)
    offset = ([number.to_i, 1].max - 1) * limit
    parts, binds = selection
    order = parts.include?(:local) ? :category_order : :alphabetic

    count, rows = CustomEmoji.read do |db|
      total = StatusGraphQueries::CountFilteredCustomEmojis.variant(*parts).call(db, **binds)
      entries = if offset < total
                  StatusGraphQueries::CustomEmojis.variant(*parts, order, :page).call(db, **binds, limit:, offset:)
                else
                  []
                end
      [total, entries]
    end

    records = rows.map { |row| CustomEmoji.instantiate(row.to_h) }
    Kaminari.paginate_array(records, total_count: count, limit:, offset:)
  end

  private

  def selection
    parts = []
    binds = {}

    @params.each do |key, value|
      next if key.to_s == 'page' || value.blank?

      case key.to_s
      when 'local'
        parts << :local
      when 'remote'
        parts << :remote unless @params[:local].present?
      when 'by_domain'
        next if @params[:local].present?

        parts << :domain
        binds[:domain] = value
      when 'shortcode'
        parts << :pattern
        binds[:pattern] = "%#{value.strip}%"
      else
        raise Mastodon::InvalidParameterError, "Unknown filter: #{key}"
      end
    end

    [parts, binds]
  end
end
