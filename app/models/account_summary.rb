# frozen_string_literal: true

# == Schema Information
#
# Table name: account_summaries
#
#  language   :string
#  sensitive  :boolean          default(FALSE), not null
#  account_id :bigint(8)        not null, primary key
#

class AccountSummary
  include ActiveModel::Model
  include ActiveModel::Attributes
  extend ActiveModel::Naming

  # Accounts who haven't posted in this long won't be updated
  MAX_STATUS_AGE = 1.week

  UPSERT_LABEL = 'AccountSummaryQueries::Upsert'.freeze
  DELETE_LABEL = 'AccountSummaryQueries::Delete'.freeze
  REFRESH_DELETE_LABEL = 'AccountSummaryQueries::RefreshDelete'.freeze
  REFRESH_UPSERT_LABEL = 'AccountSummaryQueries::RefreshUpsert'.freeze

  attribute :account_id, :integer, limit: 8
  attribute :language, :string
  attribute :sensitive, :boolean, default: false

  class << self
    def i18n_scope = :activerecord

    def model_name
      @model_name ||= ActiveModel::Name.new(self, nil, name)
    end

    def instantiate(attributes)
      attrs = attributes.to_h.transform_keys(&:to_s)
      record = new(attrs.slice(*attribute_names))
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

    def find(account_id)
      for_account(account_id) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find AccountSummary with 'account_id'=#{account_id.inspect}")
    end

    def for_account(account_id)
      id = Account.cast_id(account_id)
      return unless id

      row = read { |db| AccountSummaryQueries::Find.call(db, account_id: id) }
      from_row(row) if row
    end

    def localized(locale)
      read { |db| AccountSummaryQueries::Localized.call(db, locale: locale&.to_s) }.map { |row| from_row(row) }
    end

    def create(attributes = {})
      record = new(attributes)
      record.save
      record
    end

    def create!(attributes = {})
      record = new(attributes)
      record.save!
      record
    end

    def insert_all!(rows)
      Array(rows).each do |row|
        attrs = row.to_h.symbolize_keys
        attrs[:sensitive] = false if attrs[:sensitive].nil?
        write(UPSERT_LABEL) do |db|
          AccountSummaryQueries::Upsert.call(
            db, account_id: attrs[:account_id].to_i, language: attrs[:language], sensitive: attrs[:sensitive] == true
          )
        end
      end
      []
    end

    def refresh
      write(REFRESH_DELETE_LABEL) { |db| AccountSummaryQueries::RefreshDelete.call(db) }

      recent_only = !read { |db| AccountSummaryQueries::AnySummaries.call(db) }.nil?
      after_id = 0
      since = MAX_STATUS_AGE.ago

      loop do
        rows = read do |db|
          if recent_only
            AccountSummaryQueries::RefreshIds.variant(:after_id, :recent_only).call(
              db, after_id:, since:, limit: 1000
            )
          else
            AccountSummaryQueries::RefreshIds.variant(:after_id).call(db, after_id:, limit: 1000)
          end
        end
        break if rows.empty?

        ids = rows.map(&:id).map(&:to_i)
        write(REFRESH_UPSERT_LABEL) { |db| AccountSummaryQueries::RefreshUpsert.call(db, ids:) }
        after_id = ids.last
        break if ids.size < 1000
      end
    end
  end

  def initialize(attributes = nil)
    @new_record = true
    @destroyed = false
    super(attributes || {})
  end

  def new_record? = @new_record == true
  def persisted? = !new_record?
  def destroyed? = @destroyed == true

  def [](attribute)
    @attributes.fetch_value(attribute.to_s)
  end

  def []=(attribute, value)
    _write_attribute(attribute.to_s, value)
  end

  def account
    return @account if defined?(@account)

    @account = account_id && Account.find_by(id: account_id)
  end

  def account=(value)
    @account = value
    self.account_id = value&.id
  end

  def save
    save!
    true
  rescue Mastodon::Persistence::RecordInvalid
    false
  end

  def save!
    row = self.class.write(UPSERT_LABEL) do |db|
      AccountSummaryQueries::Upsert.call(db, account_id: account_id.to_i, language:, sensitive: sensitive == true)
    end
    attrs = row.to_h.transform_keys(&:to_s)
    assign_attributes(attrs.slice(*self.class.attribute_names))
    @new_record = false
    self
  end

  def reload(*)
    row = self.class.read { |db| AccountSummaryQueries::Find.call(db, account_id: account_id.to_i) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find AccountSummary with 'account_id'=#{account_id.inspect}" unless row

    attrs = row.to_h.transform_keys(&:to_s)
    assign_attributes(attrs.slice(*self.class.attribute_names))
    @new_record = false
    self
  end

  def destroy
    self.class.write(DELETE_LABEL) { |db| AccountSummaryQueries::Delete.call(db, account_id: account_id.to_i) }
    @destroyed = true
    self
  end

  def destroy!
    destroy
  end

  def ==(other)
    other.instance_of?(self.class) && !account_id.nil? && other.account_id == account_id
  end
  alias eql? ==

  def hash
    [self.class, account_id].hash
  end

  private

  def mark_persisted!
    @new_record = false
  end
end
