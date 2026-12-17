# frozen_string_literal: true

class Admin::StatusFilter
  KEYS = %i(
    media
    report_id
  ).freeze

  IGNORED_PARAMS = %w(page report_id).freeze

  attr_reader :params

  def initialize(account, params)
    @account = account
    @params  = params
  end

  def page(number, per:)
    params.each do |key, value|
      next if value.blank? || IGNORED_PARAMS.include?(key.to_s) || key.to_s == 'media'

      raise Mastodon::InvalidParameterError, "Unknown filter: #{key}"
    end

    offset = ([number.to_i, 1].max - 1) * per
    filters = { account_id: @account.id, media: (params[:media] || params['media']).present? }
    total, rows = Status.read do |db|
      count = AdminStatusQueries::Count.call(db, **filters)
      page = offset < count ? AdminStatusQueries::Page.call(db, **filters, limit: per, offset:) : []
      [count, page]
    end
    statuses = rows.map do |row|
      Status.instantiate(row.to_h.stringify_keys).tap { |status| status.preload_account(@account) }
    end
    Kaminari.paginate_array(statuses, total_count: total, limit: per, offset:)
  end
end
