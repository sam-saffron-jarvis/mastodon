# frozen_string_literal: true

class InviteFilter
  KEYS = %i(
    available
    expired
  ).freeze

  attr_reader :params

  def initialize(params)
    @params = params
  end

  def results(page: 1)
    filters = params.to_h.select { |_key, value| value.present? }.keys.map(&:to_sym)
    raise Mastodon::InvalidParameterError, 'Unknown invite filter' if (filters - KEYS).any?

    binds = filters.empty? ? {} : { now: Time.now.utc }
    limit = Kaminari.config.default_per_page
    offset = ([page.to_i, 1].max - 1) * limit
    total, rows = Invite.read do |db|
      count = InviteQueries::AdminCount.variant(*filters).call(db, **binds)
      records = InviteQueries::AdminPage.variant(*filters).call(db, **binds, limit:, offset:)
      [count, records]
    end
    records = rows.map { |row| Invite.instantiate(row.attributes) }
    users = User.lookup_many(records.map(&:user_id).uniq).index_by(&:id)
    records.each { |record| record.user = users.fetch(record.user_id) }
    Kaminari.paginate_array(records, total_count: total, limit:, offset:)
  end
end
