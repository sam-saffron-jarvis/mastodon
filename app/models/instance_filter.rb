# frozen_string_literal: true

class InstanceFilter
  KEYS = %i(
    limited
    by_domain
    availability
  ).freeze

  class Result
    def initialize(conditions)
      @conditions = conditions
    end

    def page(page_number)
      per = Instance.default_per_page
      number = page_number.respond_to?(:to_i) ? page_number.to_i : 1
      number = 1 if number < 1
      offset = (number - 1) * per
      total = count
      records = offset < total ? rows(limit: per, offset: offset) : []
      Kaminari.paginate_array(records, total_count: total, limit: per, offset: offset)
    end

    private

    def count
      query, parts, binds = query_parts(include_order: false)
      Instance.read { |db| query.variant(*parts).call(db, **binds) }
    end

    def rows(limit:, offset:)
      query, parts, binds = query_parts(include_order: true)
      binds = binds.merge(limit: limit, offset: offset)
      Instance.read { |db| query.variant(*parts).call(db, **binds) }
        .map { |row| Instance.from_row(row) }
    end

    def query_parts(include_order:)
      parts = []
      binds = {}
      parts << :limited_join if @conditions[:limited]
      parts << :allowed_join if @conditions[:allowed]
      parts << :unavailable_join if @conditions[:unavailable]
      if @conditions.key?(:matches_pattern)
        parts << :by_domain
        binds[:matches_pattern] = @conditions[:matches_pattern]
      end
      if @conditions.key?(:failing_domains)
        parts << :failing_domains
        binds[:failing_domains] = @conditions[:failing_domains]
      end
      query = if include_order
                case @conditions[:order]
                when :block
                  parts.delete(:limited_join)
                  InstanceQueries::FilterRowsBlock
                when :allow
                  parts.delete(:allowed_join)
                  InstanceQueries::FilterRowsAllow
                else
                  InstanceQueries::FilterRowsDefault
                end
              else
                InstanceQueries::FilterCount
              end
      [query, parts, binds]
    end
  end

  attr_reader :params

  def initialize(params)
    @params = params
  end

  def results
    Result.new(conditions)
  end

  private

  def conditions
    @conditions ||= begin
      result = { order: :default }
      params.each do |key, value|
        next unless value.present?

        case key.to_s
        when 'limited'
          result[:limited] = true
          result[:order] = :block
        when 'allowed'
          result[:allowed] = true
          result[:order] = :allow
        when 'by_domain'
          result[:matches_pattern] = "%#{value.to_s.strip}%"
        when 'availability'
          apply_availability!(result, value.to_s.strip)
        else
          raise Mastodon::InvalidParameterError, "Unknown filter: #{key}"
        end
      end
      result
    end
  end

  def apply_availability!(result, value)
    case value
    when 'failing'
      result[:failing_domains] = DeliveryFailureTracker.warning_domains
    when 'unavailable'
      result[:unavailable] = true
    else
      raise Mastodon::InvalidParameterError, "Unknown availability: #{value}"
    end
  end
end
