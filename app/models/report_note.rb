# frozen_string_literal: true

# == Schema Information
#
# Table name: report_notes
#
#  id         :bigint(8)        not null, primary key
#  content    :text             not null
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  account_id :bigint(8)        not null
#  report_id  :bigint(8)        not null
#

class ReportNote
  include ActiveModel::Model
  include ActiveModel::Attributes
  include PlainModelAssociations
  extend ActiveModel::Naming

  CONTENT_SIZE_LIMIT = 2_000

  INSERT_LABEL = 'ReportNoteQueries::Insert'.freeze
  UPDATE_LABEL = 'ReportNoteQueries::Update'.freeze
  DELETE_LABEL = 'ReportNoteQueries::Delete'.freeze
  DELETE_BY_REPORT_LABEL = 'ReportNoteQueries::DeleteByReportId'.freeze

  attribute :id, :integer, limit: 8
  attribute :content, :string
  attribute :account_id, :integer, limit: 8
  attribute :report_id, :integer, limit: 8
  attribute :created_at, ActiveModel::Type::DateTime.new
  attribute :updated_at, ActiveModel::Type::DateTime.new

  validates :content, presence: true, length: { maximum: CONTENT_SIZE_LIMIT }
  validates :account_id, presence: true, unless: -> { @account&.new_record? }
  validates :report_id, presence: true, unless: -> { @report&.new_record? }

  class Collection
    include Enumerable

    def initialize(conditions: {}, order: nil)
      @conditions = conditions.dup
      @order = order
    end

    def where(conditions = {})
      Collection.new(conditions: @conditions.merge(conditions.to_h.symbolize_keys), order: @order)
    end

    def chronological
      Collection.new(conditions: @conditions, order: :id_asc)
    end

    def new(attributes = nil, **kwargs)
      attrs = (attributes || {}).to_h.symbolize_keys.merge(kwargs)
      attrs[:report_id] ||= @conditions[:report_id] if @conditions[:report_id]
      attrs[:account_id] ||= @conditions[:account_id] if @conditions[:account_id]
      ReportNote.new(attrs)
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

    def to_a
      conds = @conditions
      rows = ReportNote.read do |db|
        if conds.key?(:report_id)
          ReportNoteQueries::ByReportId.call(db, report_id: conds[:report_id])
        elsif conds.key?(:account_id)
          ReportNoteQueries::ByAccountId.call(db, account_id: conds[:account_id])
        elsif conds.key?(:ids)
          ReportNoteQueries::ByIds.call(db, ids: Array(conds[:ids]).map(&:to_i))
        elsif conds.key?(:id)
          row = ReportNoteQueries::Find.call(db, id: conds[:id])
          row ? [row] : []
        else
          []
        end
      end
      notes = rows.map { |row| ReportNote.from_row(row) }
      notes = notes.select { |n| matches?(n) }
      notes.sort_by!(&:id)
      notes.reverse! if @order == :id_desc
      notes
    end
    alias to_ary to_a
    def ==(other) = other.respond_to?(:to_ary) && to_a == other.to_ary

    def each(&block) = to_a.each(&block)
    def empty? = to_a.empty?
    def size = to_a.size
    def count(*args, &block) = args.empty? && !block ? to_a.size : to_a.count(*args, &block)
    def first(*args) = to_a.first(*args)
    def last(*args) = to_a.last(*args)
    def exists? = !to_a.empty?
    def pluck(*cols) = to_a.map { |r| cols.size == 1 ? r.public_send(cols.first) : cols.map { |c| r.public_send(c) } }

    def delete_all
      if @conditions[:report_id]
        ReportNote.write(DELETE_BY_REPORT_LABEL) { |db| ReportNoteQueries::DeleteByReportId.call(db, report_id: @conditions[:report_id]) }
      else
        to_a.each(&:destroy)
      end
    end

    private

    def matches?(note)
      @conditions.all? do |key, value|
        case key
        when :report_id then note.report_id == value.to_i
        when :account_id then note.account_id == value.to_i
        when :id then note.id == value.to_i
        when :ids then Array(value).map(&:to_i).include?(note.id)
        else true
        end
      end
    end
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

    def all = Collection.new
    alias unscoped all

    def where(conditions = {})
      Collection.new(conditions: conditions.to_h.symbolize_keys)
    end

    def chronological
      Collection.new.chronological
    end

    def for_report_review(report_id)
      read { |db| ReportNoteQueries::ForReportReview.call(db, report_id:) }.map do |row|
        instantiate(row.note).tap { |note| note.account = Account.instantiate(row.author) }
      end
    end

    def find(id)
      row = read { |db| ReportNoteQueries::Find.call(db, id:) }
      row ? from_row(row) : raise(Mastodon::Persistence::RecordNotFound, "Couldn't find ReportNote with 'id'=#{id.inspect}")
    end

    def find_by(attributes)
      where(attributes).first
    end

    def count
      read { |db| ReportNoteQueries::Count.call(db) }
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
  end

  def initialize(attributes = nil)
    @new_record = true
    @destroyed = false
    super(attributes || {})
  end

  def new_record? = @new_record == true
  def persisted? = !new_record?
  def destroyed? = @destroyed == true

  def reload(*)
    fresh = self.class.find(id)
    assign_attributes(fresh.attributes)
    @new_record = false
    @destroyed = false
    remove_instance_variable(:@account) if instance_variable_defined?(:@account)
    remove_instance_variable(:@report) if instance_variable_defined?(:@report)
    self
  end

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
    remember_association(:account, value)
    @account = value
    self.account_id = value&.id
  end

  def report
    return @report if defined?(@report)

    @report = report_id && Report.find_by(id: report_id)
  end

  def report=(value)
    remember_association(:report, value)
    @report = value
    self.report_id = value&.id
  end

  def save
    return false unless valid?

    save!
    true
  rescue Mastodon::Persistence::RecordInvalid
    false
  end

  def save!
    raise Mastodon::Persistence::RecordInvalid.new(self) unless valid?

    persist_assigned_association(:account, :account_id) if account_id.nil?
    persist_assigned_association(:report, :report_id) if report_id.nil?
    now = Time.now.utc
    if new_record?
      row = self.class.write(INSERT_LABEL) do |db|
        ReportNoteQueries::Insert.call(db, content: content.to_s, account_id:, report_id:, created_at: now, updated_at: now)
      end
    else
      row = self.class.write(UPDATE_LABEL) do |db|
        ReportNoteQueries::Update.call(db, id:, content: content.to_s, account_id:, report_id:, updated_at: now)
      end
    end
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find ReportNote with 'id'=#{id.inspect}" unless row

    assign_row(row)
    Report.touch(report_id)
    self
  end

  def update(attributes = nil, **keywords)
    attrs = attributes.nil? ? keywords : (keywords.empty? ? attributes : attributes.to_h.merge(keywords))
    assign_attributes(attrs)
    save
  end

  def update!(attributes = nil, **keywords)
    update(attributes, **keywords) || raise(Mastodon::Persistence::RecordInvalid.new(self))
  end

  def destroy
    return if new_record? || @destroyed

    self.class.write(DELETE_LABEL) { |db| ReportNoteQueries::Delete.call(db, id:) }
    @destroyed = true
    self
  end

  def destroy!
    destroy || raise(Mastodon::Persistence::RecordNotDestroyed, 'ReportNote was not destroyed')
  end

  def to_param
    id&.to_s
  end

  def ==(other)
    other.instance_of?(self.class) && !id.nil? && other.id == id
  end
  alias eql? ==

  def hash
    [self.class, id].hash
  end

  private

  def mark_persisted!
    @new_record = false
  end

  def assign_row(row)
    attrs = row.to_h.transform_keys(&:to_s)
    assign_attributes(attrs.slice(*self.class.attribute_names))
    @new_record = false
    @destroyed = false
  end
end
