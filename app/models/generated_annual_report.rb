# frozen_string_literal: true

# == Schema Information
#
# Table name: generated_annual_reports
#
#  id             :bigint(8)        not null, primary key
#  data           :jsonb            not null
#  schema_version :integer          not null
#  share_key      :string
#  viewed_at      :datetime
#  year           :integer          not null
#  created_at     :datetime         not null
#  updated_at     :datetime         not null
#  account_id     :bigint(8)        not null
#

# Plain ActiveModel replacement for the retired GeneratedAnnualReport
# ActiveRecord model. Reads and writes use GeneratedAnnualReportQueries.
class GeneratedAnnualReport
  include ActiveModel::Model
  include ActiveModel::Attributes
  include ActiveModel::Validations::Callbacks
  extend ActiveModel::Naming

  INSERT_LABEL = 'GeneratedAnnualReportQueries::Insert'.freeze
  MARK_VIEWED_LABEL = 'GeneratedAnnualReportQueries::MarkViewed'.freeze
  DELETE_FOR_ACCOUNT_LABEL = 'GeneratedAnnualReportQueries::DeleteForAccount'.freeze

  YEAR_TYPE = ActiveModel::Type::Integer.new(limit: 4)
  private_constant :YEAR_TYPE

  attribute :id, :integer, limit: 8
  attribute :account_id, :integer, limit: 8
  attribute :data, :string
  attribute :schema_version, :integer
  attribute :share_key, :string
  attribute :viewed_at, ActiveModel::Type::DateTime.new
  attribute :year, :integer
  attribute :created_at, ActiveModel::Type::DateTime.new
  attribute :updated_at, ActiveModel::Type::DateTime.new

  def account=(value)
    @account = value
    self.account_id = value&.id
  end

  class << self
    def i18n_scope = :activerecord

    def model_name
      @model_name ||= ActiveModel::Name.new(self, nil, name)
    end

    def instantiate(attributes)
      record = new(attributes)
      record.send(:mark_persisted!)
      record
    end

    def from_row(row)
      instantiate(row.to_h)
    end

    def read
      Qsql.source.with(connection_owner: ApplicationRecord) { |db| yield db }
    end

    def write(label)
      if Mastodon::QsqlRuntime.ar_free?
        Qsql.source.with(connection_owner: ApplicationRecord, allowed_writes: [label]) { |db| yield db }
      else
        Qsql.source.with(connection_owner: ApplicationRecord) { |db| yield db }
      end
    end

    def delete_for_account(account_id)
      write(DELETE_FOR_ACCOUNT_LABEL) { |db| GeneratedAnnualReportQueries::DeleteForAccount.call(db, account_id:) }
    end

    def pending_for_account(account_id)
      read { |db| GeneratedAnnualReportQueries::PendingForAccount.call(db, account_id:) }.map { |row| from_row(row) }
    end

    def count
      read { |db| GeneratedAnnualReportQueries::Count.call(db) }
    end

    def available_for?(account_id, year)
      !read { |db| GeneratedAnnualReportQueries::Exists.call(db, account_id:, year:) }.nil?
    end

    def lookup(id)
      row = read { |db| GeneratedAnnualReportQueries::FindById.call(db, id:) }
      from_row(row) if row
    end

    def find_owned!(account_id, year)
      row = read { |db| GeneratedAnnualReportQueries::FindByAccountAndYear.call(db, account_id:, year:) }
      raise Mastodon::Persistence::RecordNotFound, "Couldn't find GeneratedAnnualReport" unless row

      from_row(row)
    end

    def find_shared!(account_id, year, share_key)
      cast_year = YEAR_TYPE.serialize(year)
      if cast_year
        row = read { |db| GeneratedAnnualReportQueries::FindByAccountYearShareKey.call(db, account_id:, year: cast_year, share_key:) }
        return from_row(row) if row
      end

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find GeneratedAnnualReport"
    rescue ActiveModel::RangeError
      raise Mastodon::Persistence::RecordNotFound, "Couldn't find GeneratedAnnualReport"
    end

    def find(id)
      lookup(id) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find GeneratedAnnualReport with 'id'=#{id.inspect}")
    end

    def create(account: nil, account_id: nil, year:, schema_version:, data:, share_key: nil, viewed_at: nil)
      id = account_id || account&.id
      now = Time.now.utc
      encoded = data.is_a?(String) ? data : ActiveSupport::JSON.encode(data)
      row = write(INSERT_LABEL) do |db|
        GeneratedAnnualReportQueries::Insert.call(
          db,
          account_id: id, data: encoded, schema_version:, share_key:, viewed_at:,
          year:, created_at: now, updated_at: now
        )
      end
      from_row(row)
    end
  end

  def initialize(attributes = nil)
    @new_record = true
    super(attributes || {})
  end

  def new_record? = @new_record == true
  def persisted? = !new_record?

  def save!
    raise ArgumentError, 'annual report contents are immutable once generated' unless new_record?

    @account.save! if @account&.new_record?
    self.account_id ||= @account&.id
    created = self.class.create(account_id:, year:, schema_version:, data:, share_key:, viewed_at:)
    assign_attributes(created.attributes)
    mark_persisted!
    true
  end

  def reload(*)
    fresh = self.class.find(id)
    assign_attributes(fresh.attributes)
    @new_record = false
    @account = nil
    self
  end

  def read_attribute_for_serialization(name)
    public_send(name)
  end

  def [](attribute)
    @attributes.fetch_value(attribute.to_s)
  end

  def []=(attribute, value)
    _write_attribute(attribute.to_s, value)
  end

  def data
    raw = self[:data]
    raw.is_a?(String) ? ActiveSupport::JSON.decode(raw) : raw
  end

  def data=(value)
    self[:data] = value.is_a?(String) ? value : ActiveSupport::JSON.encode(value)
  end

  def account
    return @account if defined?(@account) && @account
    return nil if account_id.nil?

    @account = Account.find_by(id: account_id)
  end

  def viewed?
    viewed_at.present?
  end

  def view!
    now = Time.now.utc
    self.class.write(MARK_VIEWED_LABEL) do |db|
      GeneratedAnnualReportQueries::MarkViewed.call(db, id:, now:)
    end
    self.viewed_at = now
    self.updated_at = now
    true
  end

  def account_ids
    case schema_version
    when 1
      data['most_reblogged_accounts'].pluck('account_id') + data['commonly_interacted_with_accounts'].pluck('account_id')
    when 2
      [account_id]
    end
  end

  def status_ids
    (data['top_statuses'] || {}).values.compact
  end

  private

  def mark_persisted!
    @new_record = false
  end
end
