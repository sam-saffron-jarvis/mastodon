# frozen_string_literal: true

# A bounded read of the trend review pages; filters and ordering are owned by
# the named SQL statements rather than by a generic relation.
class Trends::ReviewResults
  Count = Data.define(:value)

  def initialize(model, page_query:, count_query:, binds:, preloaded: [], &hydrate)
    @model = model
    @page_query = page_query
    @count_query = count_query
    @binds = binds
    @preloaded = preloaded
    @hydrate = hydrate
  end

  def includes(*associations)
    missing = associations - @preloaded
    raise ArgumentError, "Trend review page does not preload #{missing.join(', ')}" if missing.any?

    self
  end

  def count
    @model.read { |db| @count_query.call(db, **@binds) }
  end

  def async_count
    Count.new(count)
  end

  def page(number)
    limit = @model.default_per_page
    offset = ([number.to_i, 1].max - 1) * limit
    total = count
    records = if offset < total
                rows = @model.read { |db| @page_query.call(db, **@binds, limit: limit, offset: offset) }
                rows.map(&@hydrate)
              else
                []
              end
    Kaminari.paginate_array(records, total_count: total, limit: limit, offset: offset)
  end
end
