# frozen_string_literal: true

module Filters::Export
  STATUS_BATCH_SIZE = 1_000

  module_function

  def json(account)
    filters = FilterRepository.new(account).categories(ordered: true)
    statuses = load_status_addresses(account.id, filters.flat_map { |filter| filter.statuses.map(&:status_id) }.uniq)

    categories = filters.map do |filter|
      {
        title: filter.title,
        expires_at: filter.expires_at,
        context: filter.context,
        action: filter.action,
        keywords_attributes: filter.keywords.map { |keyword| { keyword: keyword.keyword, whole_word: keyword.whole_word } },
        statuses: filter.statuses.map { |rule| ActivityPub::TagManager.instance.uri_for(statuses[rule.status_id]) },
      }
    end
    JSON.generate(custom_filters: categories)
  end

  def load_status_addresses(account_id, ids)
    authors = {}
    ids.each_slice(STATUS_BATCH_SIZE).each_with_object({}) do |batch, statuses|
      rows = Qsql.source.with(connection_owner: ApplicationRecord) do |db|
        Filters::Queries::ExportStatuses.call(db, ids: batch, account_id:)
      end
      rows.each do |row|
        status = Status.instantiate(row.to_h.except(:export_author))
        if status.local?
          status.preload_account(authors[status.account_id] ||= Account.instantiate(row.export_author))
        end
        statuses[status.id] = status
      end
    end
  end
  private_class_method :load_status_addresses
end
