# frozen_string_literal: true

module Filters::SettingsStatusPage
  Result = Data.define(:filter_id, :title, :rules)
  Rule = Data.define(:id, :status)
  ID_TYPE = ActiveModel::Type::Integer.new(limit: 8)
  private_constant :Result, :Rule, :ID_TYPE

  def self.load(account_id, id, page:, limit:)
    id = filter_id!(id)
    number = page.respond_to?(:to_i) ? page.to_i : 1
    offset = ([number, 1].max - 1) * limit
    database_offset = [offset, (2**63) - 1].min
    rows = Qsql.source.with(connection_owner: ApplicationRecord) do |db|
      Filters::Queries::SettingsStatusPage.call(db, account_id:, id:, limit:, offset: database_offset)
    end
    summary = rows.first || raise(Mastodon::Persistence::RecordNotFound)
    rules = rows.filter_map do |row|
      next unless row.rule_id

      status = Status.instantiate(row.status_attributes) if row.status_attributes
      Rule.new(id: row.rule_id, status:)
    end
    Result.new(filter_id: summary.filter_id, title: summary.title,
               rules: Kaminari.paginate_array(rules, total_count: summary.total_count, limit:, offset:))
  end

  def self.filter_id!(id)
    ID_TYPE.serialize(id) || raise(Mastodon::Persistence::RecordNotFound)
  rescue ActiveModel::RangeError
    raise Mastodon::Persistence::RecordNotFound
  end
  private_class_method :filter_id!
end
