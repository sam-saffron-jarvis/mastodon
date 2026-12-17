# frozen_string_literal: true

class Admin::TagFilter
  KEYS = %i(status name order).freeze
  STATUSES = %w(reviewed review_requested unreviewed trendable not_trendable usable not_usable).freeze
  ORDERS = %w(newest oldest).freeze

  def initialize(params)
    @params = params.to_h.symbolize_keys
  end

  def results
    parts, binds = filters
    order = sort
    Admin::ReadSelection.new { load_tags(parts + order, binds) }
  end

  def page(number, per:)
    parts, binds = filters
    order = sort
    total = Tag.read do |db|
      query = parts.empty? ? TagQueries::AdminCount : TagQueries::AdminCount.variant(*parts)
      query.call(db, **binds)
    end
    offset = ([number.to_i, 1].max - 1) * per
    records = offset < total ? load_tags(parts + order + [:page], binds.merge(limit: per, offset: offset)) : []
    Kaminari.paginate_array(records, total_count: total, limit: per, offset: offset)
  end

  private

  def load_tags(parts, binds)
    Tag.read { |db| TagQueries::AdminList.variant(*parts).call(db, **binds) }.map { |row| Tag.instantiate(row.to_h) }
  end

  def filters
    parts = []
    binds = {}
    @params.each do |key, value|
      next if key == :page || value.blank?
      raise Mastodon::InvalidParameterError, "Unknown filter: #{key}" unless KEYS.include?(key)

      case key
      when :status
        status = value.to_s
        raise Mastodon::InvalidParameterError, "Unknown status: #{value}" unless STATUSES.include?(status)

        parts << (status == 'trendable' && Setting.trendable_by_default ? :trendable_by_default : status.to_sym)
      when :name
        parts << :name
        binds[:pattern] = Tag.search_prefix_for(Tag.normalize_value_for(:name, value))
      end
    end
    [parts, binds]
  end

  def sort
    order = @params[:order].presence&.to_s || 'newest'
    raise Mastodon::InvalidParameterError, "Unknown order: #{order}" unless ORDERS.include?(order)

    [(:by_name if @params[:name].present?), order.to_sym].compact
  end
end
