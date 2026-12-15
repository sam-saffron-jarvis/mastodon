# frozen_string_literal: true

# == Schema Information
#
# Table name: reports
#
#  id                         :bigint(8)        not null, primary key
#  action_taken_at            :datetime
#  category                   :integer          default("other"), not null
#  comment                    :text             default(""), not null
#  forwarded                  :boolean
#  rule_ids                   :bigint(8)        is an Array
#  status_ids                 :bigint(8)        default([]), not null, is an Array
#  uri                        :string
#  created_at                 :datetime         not null
#  updated_at                 :datetime         not null
#  account_id                 :bigint(8)        not null
#  action_taken_by_account_id :bigint(8)
#  application_id             :bigint(8)
#  assigned_account_id        :bigint(8)
#  target_account_id          :bigint(8)        not null
#

class Report
  include ActiveModel::Model
  include ActiveModel::Attributes
  extend ActiveModel::Naming
  include PlainModelAssociations

  COMMENT_SIZE_LIMIT = 1_000

  INSERT_LABEL = 'ReportQueries::Insert'.freeze
  UPDATE_LABEL = 'ReportQueries::Update'.freeze
  DELETE_LABEL = 'ReportQueries::Delete'.freeze
  TOUCH_LABEL = 'ReportQueries::Touch'.freeze

  UNCHANGED = Object.new.freeze
  private_constant :UNCHANGED

  CATEGORIES = {
    'other' => 0,
    'spam' => 1_000,
    'legal' => 1_500,
    'violation' => 2_000,
  }.freeze

  class ArrayType < ActiveModel::Type::Value
    def cast(value)
      return nil if value.nil?
      return value.map(&:to_i) if value.is_a?(Array)

      str = value.to_s
      items = if str.start_with?('{') && str.end_with?('}')
                PG::TextDecoder::Array.new.decode(str)
              else
                str.split(',').map(&:strip).reject(&:empty?)
              end
      items.map(&:to_i)
    rescue StandardError
      []
    end

    def serialize(value)
      value
    end
  end

  attribute :id, :integer, limit: 8
  attribute :action_taken_at, ActiveModel::Type::DateTime.new
  attribute :category, :integer, default: 0
  attribute :comment, :string, default: ''
  attribute :forwarded, :boolean
  attribute :rule_ids, ArrayType.new
  attribute :status_ids, ArrayType.new, default: -> { [] }
  attribute :uri, :string
  attribute :created_at, ActiveModel::Type::DateTime.new
  attribute :updated_at, ActiveModel::Type::DateTime.new
  attribute :account_id, :integer, limit: 8
  attribute :action_taken_by_account_id, :integer, limit: 8
  attribute :application_id, :integer, limit: 8
  attribute :assigned_account_id, :integer, limit: 8
  attribute :target_account_id, :integer, limit: 8

  validates :comment, length: { maximum: COMMENT_SIZE_LIMIT }, if: :local?
  validate :validate_rule_ids_absence
  validate :validate_rule_ids

  class CollectionsProxy
    include Enumerable

    def initialize(report)
      @report = report
      @records = report.reported_collections
    end

    def to_a = @records
    alias to_ary to_a

    def each(&block) = to_a.each(&block)
    def empty? = to_a.empty?
    def size = to_a.size
    def ==(other) = other.respond_to?(:to_ary) && to_a == other.to_ary

    def <<(items)
      Array(items).flatten.compact.each do |collection|
        @report.append_collection!(collection)
        @records << collection unless @records.include?(collection)
      end
      self
    end
  end

  class Collection
    include Enumerable

    attr_accessor :merge_ids

    def initialize(conditions = {}, order_part: nil, limit_value: nil, offset_value: nil, merge_ids: nil)
      @conditions = conditions.dup
      @order_part = order_part
      @limit_value = limit_value
      @offset_value = offset_value
      @merge_ids = merge_ids
      @any_status_id = nil
    end

    def where(conditions = nil, **kwargs)
      conds = (conditions || {}).to_h.symbolize_keys.merge(kwargs)
      dup_collection.tap { |c| c.send(:apply_conditions, conds) }
    end

    def create!(attributes = {})
      scope = @conditions.slice(:account_id, :target_account_id)
      raise ArgumentError, 'unsupported report creation scope' unless scope.keys.sort == @conditions.keys.sort

      attrs = attributes.symbolize_keys
      attrs.delete(:account) if scope.key?(:account_id)
      attrs.delete(:target_account) if scope.key?(:target_account_id)
      Report.create!(attrs.merge(scope))
    end

    def not(conditions = {})
      dup_collection.tap do |c|
        conditions.to_h.symbolize_keys.each do |key, value|
          raise ArgumentError, "unsupported Report not condition #{key.inspect}" unless key == :id

          c.conditions[:not_id] = value.to_i
        end
      end
    end

    def spam
      where(category: :spam)
    end

    def unresolved
      dup_collection.tap { |c| c.conditions[:unresolved] = true }
    end

    def resolved
      dup_collection.tap { |c| c.conditions[:resolved] = true }
    end

    def order(ordering = nil)
      return self if ordering.nil?

      dup_collection.tap do |c|
        key, dir = ordering.is_a?(Hash) ? ordering.first : [ordering, :asc]
        c.instance_variable_set(:@order_part, key.to_sym == :id && dir.to_s.downcase == 'desc' ? :order_id_desc : :order_id_asc)
      end
    end

    def reorder(ordering = nil)
      order(ordering)
    end

    def limit(value)
      dup_collection.tap { |c| c.instance_variable_set(:@limit_value, value.to_i) }
    end

    def offset(value)
      dup_collection.tap { |c| c.instance_variable_set(:@offset_value, value.to_i) }
    end

    def merge(other)
      other_ids = if other.is_a?(Collection)
                    other.pluck(:id)
                  elsif other.respond_to?(:to_a)
                    other.to_a.map { |r| r.respond_to?(:id) ? r.id : r.to_i }
                  else
                    Array(other).map { |r| r.respond_to?(:id) ? r.id : r.to_i }
                  end
      dup_collection.tap do |c|
        c.merge_ids = c.merge_ids ? (c.merge_ids & other_ids) : other_ids
      end
    end

    def find(id)
      record = Report.find(id)
      if @conditions.empty? || matches_conditions?(record)
        record
      else
        raise Mastodon::Persistence::RecordNotFound, "Couldn't find Report with 'id'=#{id.inspect}"
      end
    end

    def find_by(attributes)
      where(attributes).first
    end

    def find_by!(attributes)
      find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Report")
    end

    def exists?(condition = nil)
      if condition.is_a?(Array) && condition.size == 2 && condition[0].to_s.match?(/\A\?\s*=\s*ANY\(status_ids\)\z/)
        dup_collection.tap { |c| c.instance_variable_set(:@any_status_id, condition[1].to_i) }.to_a.any?
      elsif condition.is_a?(Hash)
        where(condition).exists?
      elsif condition.nil?
        to_a.any?
      else
        raise ArgumentError, "unsupported Report exists? condition #{condition.inspect}"
      end
    end

    def count(*args, &block)
      return to_a.count(*args, &block) if args.any? || block
      return to_a.size unless simple_countable?

      parts, binds = filter_parts_and_binds
      Report.read { |db| ReportQueries::CountFiltered.variant(*parts).call(db, **binds) }
    end
    alias async_count count

    def pluck(*columns)
      to_a.map do |record|
        columns.size == 1 ? record.public_send(columns.first) : columns.map { |c| record.public_send(c) }
      end
    end

    def select(*columns)
      columns.size == 1 ? pluck(columns.first) : to_a
    end

    def find_each(&block)
      return enum_for(:find_each) unless block

      to_a.each(&block)
    end

    def find_in_batches(batch_size: 1000)
      to_a.each_slice(batch_size.to_i) { |batch| yield batch }
    end

    def in_batches(of: 1000)
      return enum_for(:in_batches, of:) unless block_given?

      find_in_batches(batch_size: of) { |batch| yield batch }
    end

    def destroy_all
      to_a.each(&:destroy)
    end

    def delete_all
      to_a.each(&:destroy)
    end

    def to_a
      parts, binds = filter_parts_and_binds
      if @order_part
        parts << @order_part
      end
      if @limit_value
        parts << :limit
        binds[:limit] = @limit_value
      end
      if @offset_value
        parts << :offset
        binds[:offset] = @offset_value
      end
      rows = Report.read { |db| ReportQueries::Collection.variant(*parts).call(db, **binds) }
      rows.map { |row| Report.from_row(row) }
    end
    alias to_ary to_a

    def each(&block)
      return to_a.each unless block

      to_a.each(&block)
    end

    def empty? = to_a.empty?
    def any?(*args, &block) = to_a.any?(*args, &block)
    def size = to_a.size
    alias length size
    def first(*args) = to_a.first(*args)
    def last(*args) = to_a.last(*args)
    def [](index) = to_a[index]
    def include?(record) = to_a.include?(record)
    def ==(other) = to_a == (other.respond_to?(:to_a) ? other.to_a : other)

    def inspect
      to_a.inspect
    end

    attr_reader :conditions

    protected

    def dup_collection
      copy = Collection.new(@conditions, order_part: @order_part, limit_value: @limit_value, offset_value: @offset_value, merge_ids: merge_ids)
      copy.instance_variable_set(:@any_status_id, @any_status_id)
      copy
    end

    private

    def simple_countable?
      @order_part.nil? && @limit_value.nil? && @offset_value.nil? && @any_status_id.nil?
    end

    def filter_parts_and_binds
      parts = []
      binds = {}
      conds = @conditions
      if conds.key?(:id)
        parts << :id
        binds[:id] = conds[:id].to_i
      end
      if conds.key?(:ids)
        parts << :ids
        binds[:ids] = Array(conds[:ids]).map(&:to_i)
      end
      if conds.key?(:account_id)
        parts << :account_id
        binds[:account_id] = conds[:account_id].to_i
      end
      if conds.key?(:account_ids)
        parts << :account_ids
        binds[:account_ids] = Array(conds[:account_ids]).map(&:to_i)
      end
      if conds.key?(:target_account_id)
        parts << :target_account_id
        binds[:target_account_id] = conds[:target_account_id].to_i
      end
      if conds.key?(:target_account_ids)
        parts << :target_account_ids
        binds[:target_account_ids] = Array(conds[:target_account_ids]).map(&:to_i)
      end
      parts << :unresolved if conds[:unresolved]
      parts << :resolved if conds[:resolved]
      if conds.key?(:category)
        parts << :category
        binds[:category] = conds[:category].to_i
      end
      if @any_status_id
        parts << :any_status_id
        binds[:status_id] = @any_status_id
      end
      if merge_ids
        parts << :merge_ids
        binds[:merge_ids] = merge_ids
      end
      if conds[:action_taken_at_range]
        range = conds[:action_taken_at_range]
        if range.begin
          parts << :action_taken_at_gte
          binds[:action_after] = range.begin
        end
        if range.end
          parts << (range.exclude_end? ? :action_taken_at_lt : :action_taken_at_lte)
          binds[:action_before] = range.end
        end
      end
      if conds[:created_at_range]
        range = conds[:created_at_range]
        if range.begin
          parts << :created_at_gte
          binds[:created_after] = range.begin
        end
        if range.end
          parts << (range.exclude_end? ? :created_at_lt : :created_at_lte)
          binds[:created_before] = range.end
        end
      end
      if conds.key?(:not_id)
        parts << :not_id
        binds[:not_id] = conds[:not_id].to_i
      end
      if conds.key?(:id_lt)
        parts << :id_lt
        binds[:before_id] = conds[:id_lt].to_i
      end
      if conds.key?(:id_gt)
        parts << :id_gt
        binds[:after_id] = conds[:id_gt].to_i
      end
      [parts, binds]
    end

    def apply_conditions(conds)
      conds.each do |key, value|
        case key
        when :id
          @conditions[:id] = value.to_i
        when :ids
          @conditions[:ids] = Array(value).map(&:to_i)
        when :account_id
          @conditions[:account_id] = value.respond_to?(:id) ? value.id : value.to_i
        when :account
          if value.respond_to?(:pluck)
            @conditions[:account_ids] = value.pluck(:id)
          elsif value.respond_to?(:id)
            @conditions[:account_id] = value.id
          else
            @conditions[:account_id] = value.to_i
          end
        when :target_account_id
          @conditions[:target_account_id] = value.respond_to?(:id) ? value.id : value.to_i
        when :target_account
          ids = if value.is_a?(Account)
                  [value.id]
                elsif value.respond_to?(:pluck)
                  value.pluck(:id)
                else
                  Array(value).map { |v| v.respond_to?(:id) ? v.id : v.to_i }
                end
          @conditions[:target_account_ids] = ids
        when :action_taken_at
          apply_time_condition(:action_taken_at_range, value)
        when :created_at
          apply_time_condition(:created_at_range, value)
        when :category
          @conditions[:category] = normalize_category(value)
        when :unresolved
          @conditions[:unresolved] = value
        when :resolved
          @conditions[:resolved] = value
        when :id_lt
          @conditions[:id_lt] = value.to_i
        when :id_gt
          @conditions[:id_gt] = value.to_i
        when :not_id
          @conditions[:not_id] = value.to_i
        else
          raise ArgumentError, "unsupported Report condition #{key.inspect}"
        end
      end
    end

    def apply_time_condition(key, value)
      case value
      when Range
        @conditions[key] = Range.new(cast_time_bound(value.begin), cast_time_bound(value.end), value.exclude_end?)
      when Time, Date, ActiveSupport::TimeWithZone
        bound = cast_time_bound(value)
        @conditions[key] = (bound..bound)
      when nil
        @conditions[:unresolved] = true if key == :action_taken_at_range
      else
        raise ArgumentError, "unsupported Report time condition #{value.inspect}"
      end
    end

    def cast_time_bound(value)
      return nil if value.nil?
      return Time.utc(value.year, value.month, value.day) if value.is_a?(Date) && !value.is_a?(DateTime)

      value
    end

    def normalize_category(value)
      return value if value.is_a?(Integer)
      return CATEGORIES[value.to_s] if CATEGORIES.key?(value.to_s)

      raise ArgumentError, "'#{value}' is not a valid category"
    end

    def matches_conditions?(record)
      @conditions.all? do |key, value|
        case key
        when :id then record.id == value.to_i
        when :ids then Array(value).map(&:to_i).include?(record.id)
        when :account_id then record.account_id == value.to_i
        when :target_account_id then record.target_account_id == value.to_i
        when :target_account_ids then Array(value).map(&:to_i).include?(record.target_account_id)
        when :unresolved then value ? !record.action_taken? : true
        when :resolved then value ? record.action_taken? : true
        when :not_id then record.id != value.to_i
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

    def categories
      CATEGORIES
    end

    def instantiate(attributes)
      attrs = attributes.to_h.stringify_keys
      collection_ids = attrs.delete('collection_ids')
      record = new(attrs.slice(*attribute_names))
      record.instance_variable_set(:@collection_ids_cache, collection_ids) if collection_ids
      record.send(:mark_persisted!)
      record
    end

    def from_row(row)
      h = row.to_h.transform_keys(&:to_s)
      h['rule_ids'] = h['rule_ids'] ? Array(h['rule_ids']).map(&:to_i) : nil
      h['status_ids'] = Array(h['status_ids']).map(&:to_i)
      instantiate(h)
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

    def all
      Collection.new
    end
    alias unscoped all

    def none
      where(ids: [])
    end

    def unresolved
      Collection.new.unresolved
    end

    def resolved
      Collection.new.resolved
    end

    def where(conditions = nil, **kwargs)
      Collection.new.where(conditions || {}, **kwargs)
    end

    def order(ordering = nil)
      Collection.new.order(ordering)
    end

    def find(id)
      lookup(id) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Report with 'id'=#{id.inspect}")
    end

    def lookup(id)
      return if id.nil?

      row = read { |db| ReportQueries::Find.call(db, id:) }
      row && from_row(row)
    end

    def filed_by_account(account_id)
      read { |db| ReportQueries::FiledBy.call(db, account_id:) }.map { |row| from_row(row) }
    end

    def targeting_account(account_id)
      read { |db| ReportQueries::Targeting.call(db, account_id:) }.map { |row| from_row(row) }
    end

    def filed_count(account_id)
      read { |db| ReportQueries::CountFiled.call(db, account_id:) }
    end

    def targeting_count(account_id)
      read { |db| ReportQueries::CountTargeting.call(db, account_id:) }
    end

    def open_for_target(target_account_id)
      read { |db| ReportQueries::OpenForTarget.call(db, target_account_id:) }.map { |row| from_row(row) }
    end

    def already_reported?(reporter_id:, target_account_id:)
      read { |db| ReportQueries::AlreadyReported.call(db, reporter_id:, target_account_id:) }
    end

    def open_evidence?(target_account_id:, status_id:)
      read { |db| ReportQueries::HasOpenEvidence.call(db, target_account_id:, status_id:) }
    end

    def open_evidence_ids(target_account_id)
      read { |db| ReportQueries::OpenEvidenceIds.call(db, target_account_id:) }
    end

    def find_by(attributes)
      where(attributes).first
    end

    def find_by!(attributes)
      find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Report")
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

    def last = order(id: :desc).limit(1).first

    def count
      read { |db| ReportQueries::Count.call(db) }
    end

    def destroy_all
      all.each(&:destroy)
    end

    def review_status_evidence(ids)
      cast_ids = ids.filter_map { |id| Status.cast_id(id) }.uniq
      read { |db| ReportQueries::EvidenceForReview.call(db, ids: cast_ids) }.map do |row|
        status = Status.instantiate(row.status)
        status.preload_account(Account.instantiate(row.author))
        status.preload_application(row.application && Doorkeeper::Application.instantiate(row.application))
        status.preload_media_attachments(Array(row.media).map { |data| MediaAttachment.instantiate(data).preload_status(status.discarded? ? nil : status) })
        card_link = row.card_link && PreviewCardsStatus.instantiate(row.card_link)
        card_link&.preload_preview_card(row.card && PreviewCard.instantiate(row.card))
        status.preload_preview_cards_status(card_link)
      end
    end

    def evidence_statuses(ids)
      cast_ids = ids.filter_map { |id| Status.cast_id(id) }.uniq
      read { |db| ReportQueries::EvidenceStatuses.call(db, ids: cast_ids) }
        .map { |row| Status.instantiate(row.to_h) }
    end

    def owned_collection_ids(account_id, ids, require_all: false)
      return [] if ids.empty?

      cast_ids = ids.map { |id| ::Collection.cast_id(id) }
      found = read { |db| ReportQueries::OwnedCollectionIds.call(db, account_id:, ids: cast_ids.compact.uniq) }
      return found unless require_all

      permitted = found.to_set
      cast_ids.zip(ids).map do |id, submitted|
        raise Mastodon::Persistence::RecordNotFound, "Couldn't find Collection with 'id'=#{submitted.inspect}" unless permitted.include?(id)

        id
      end
    end

    def touch(id)
      return if id.nil?

      write(TOUCH_LABEL) { |db| ReportQueries::Touch.call(db, id: id.to_i, updated_at: Time.now.utc) }
    end
  end

  def initialize(attributes = nil)
    @new_record = true
    @destroyed = false
    @category_changed = true
    @rule_ids_changed = true
    @collection_ids_cache = nil
    @pending_collection_ids = nil
    super(attributes || {})
  end

  def new_record? = @new_record == true
  def persisted? = !new_record? && !destroyed?
  def destroyed? = @destroyed == true

  def [](attribute)
    @attributes.fetch_value(attribute.to_s)
  end

  def []=(attribute, value)
    _write_attribute(attribute.to_s, value)
  end

  def category
    CATEGORIES.key(self[:category].to_i) || 'other'
  end

  def category=(value)
    new_value = normalize_category_value(value)
    changed = new_record? || self[:category].to_i != new_value
    self[:category] = new_value
    @category_changed = true if changed
  end

  CATEGORIES.each_key do |name|
    define_method(:"#{name}?") { category == name }
  end

  def category_changed?
    @category_changed == true
  end

  def rule_ids=(value)
    cast = value.nil? ? [] : Array(value).map(&:to_i)
    old = self[:rule_ids]
    @rule_ids_changed = true if old.nil? || old != cast || new_record?
    self[:rule_ids] = value.nil? ? nil : cast
  end

  def rule_ids_changed?
    @rule_ids_changed == true
  end

  def status_ids=(value)
    self[:status_ids] = value.nil? ? [] : Array(value).map(&:to_i)
  end

  def forwarded?
    forwarded == true
  end

  def local?
    account&.local? || false
  end

  def preload_review_accounts(accounts)
    @account = accounts[account_id]
    preload_target_account(accounts[target_account_id])
    @assigned_account = accounts[assigned_account_id]
    @action_taken_by_account = accounts[action_taken_by_account_id]
    self
  end

  def preload_target_account(record)
    @target_account = record
    self
  end

  def account
    return @account if defined?(@account) && @account&.id == account_id

    @account = account_id && Account.find_by(id: account_id)
  end

  def account=(value)
    remember_association(:account, value)
    @account = value
    self.account_id = value&.id
  end

  def target_account
    return @target_account if defined?(@target_account) && @target_account&.id == target_account_id

    @target_account = target_account_id && Account.find_by(id: target_account_id)
  end

  def target_account=(value)
    remember_association(:target_account, value)
    preload_target_account(value)
    self.target_account_id = value&.id
  end

  def action_taken_by_account
    return @action_taken_by_account if defined?(@action_taken_by_account) && @action_taken_by_account&.id == action_taken_by_account_id

    @action_taken_by_account = action_taken_by_account_id && Account.find_by(id: action_taken_by_account_id)
  end

  def action_taken_by_account=(value)
    remember_association(:action_taken_by_account, value)
    @action_taken_by_account = value
    self.action_taken_by_account_id = value&.id
  end

  def assigned_account
    return @assigned_account if defined?(@assigned_account) && @assigned_account&.id == assigned_account_id

    @assigned_account = assigned_account_id && Account.find_by(id: assigned_account_id)
  end

  def assigned_account=(value)
    remember_association(:assigned_account, value)
    @assigned_account = value
    self.assigned_account_id = value&.id
  end

  def application
    return @application if defined?(@application) && @application&.id == application_id

    @application = application_id && Doorkeeper::Application.find_by(id: application_id)
  end

  def application=(value)
    remember_association(:application, value)
    @application = value
    self.application_id = value&.id
  end

  def reported_collections
    rows = if new_record?
             self.class.read { |db| FeaturedCollections::Queries::CollectionsByIds.call(db, ids: Array(@pending_collection_ids)) }
           else
             self.class.read { |db| ReportQueries::ReportedCollections.call(db, report_id: id) }
           end
    rows.map { |row| ::Collection.instantiate(row.to_h) }
  end

  def add_collection_evidence!(ids)
    change_collection_evidence! do |links|
      (ids - links.map(&:collection_id)).each { |cid| CollectionReport.create!(collection_id: cid, report_id: id) }
    end
  end

  def remove_collection_evidence!(ids)
    removed = ids.to_set
    change_collection_evidence! do |links|
      links.each { |link| link.destroy! if removed.include?(link.collection_id) }
    end
  end

  def collections
    CollectionsProxy.new(self)
  end

  def collections=(value)
    self.collection_ids = Array(value).flatten.compact.map(&:id)
  end

  def collection_ids
    return @collection_ids_cache if @collection_ids_cache
    return Array(@pending_collection_ids) if new_record?

    CollectionReport.links_for_report(id).map(&:collection_id)
  end

  def collection_ids=(value)
    ids = Array(value).flatten.compact.map(&:to_i)
    @collection_ids_cache = nil
    if persisted?
      allowed = self.class.read { |db| FeaturedCollections::Queries::CollectionsByIds.call(db, ids:) }.map(&:id)
      links = CollectionReport.links_for_report(id)
      links.each { |link| link.destroy! unless allowed.include?(link.collection_id) }
      (ids.uniq & allowed).difference(links.map(&:collection_id)).each do |cid|
        CollectionReport.create!(collection_id: cid, report_id: id)
      end
    else
      @pending_collection_ids = ids
    end
  end

  def append_collection!(collection)
    @collection_ids_cache = nil
    if persisted?
      CollectionReport.find_or_create_by!(collection_id: collection.id, report_id: id)
    else
      @pending_collection_ids = (Array(@pending_collection_ids) + [collection.id]).uniq
    end
  end

  def collection_reports
    CollectionReport.where(report_id: id)
  end

  def notes
    ReportNote::Collection.new(id)
  end

  def object_type
    :flag
  end

  def statuses
    self.class.evidence_statuses(Array(status_ids))
  end

  def statuses_for_review
    self.class.review_status_evidence(Array(status_ids))
  end

  def media_attachments_count
    return 0 if status_ids.blank?

    self.class.read { |db| ReportQueries::EvidenceMediaCount.call(db, ids: Array(status_ids)) }
  end

  def rules
    Rule.with_discarded.where(id: Array(rule_ids))
  end

  def assign_to_self!(current_account)
    write_review_change!(ReportQueries::SetAssignment, assigned_account_id: current_account.id)
  end

  def unassign!
    write_review_change!(ReportQueries::SetAssignment, assigned_account_id: nil)
  end

  def resolve!(acting_account)
    write_review_change!(ReportQueries::SetResolution, action_taken_at: Time.now.utc, action_taken_by_account_id: acting_account.id)
  end

  def unresolve!
    write_review_change!(ReportQueries::SetResolution, action_taken_at: nil, action_taken_by_account_id: nil)
  end

  def change_reason!(category: UNCHANGED, rule_ids: UNCHANGED)
    self.category = category unless category.equal?(UNCHANGED)
    self.rule_ids = rule_ids unless rule_ids.equal?(UNCHANGED)
    raise Mastodon::Persistence::RecordInvalid.new(self) unless valid?

    write_review_change!(ReportQueries::SetReason, category: self[:category], rule_ids: self[:rule_ids])
  end

  def add_status_evidence!(ids)
    write_review_change!(ReportQueries::AppendStatusEvidence, ids:)
  end

  def remove_status_evidence!(ids)
    write_review_change!(ReportQueries::RemoveStatusEvidence, ids:)
  end

  def action_taken?
    action_taken_at.present?
  end

  alias action_taken action_taken?

  def unresolved?
    !action_taken?
  end

  def unresolved_siblings?
    self.class.read { |db| ReportQueries::HasUnresolvedSibling.call(db, id:, target_account_id:) }
  end

  def to_log_human_identifier
    id
  end

  def history
    self.class.read do |db|
      rows = ReportQueries::History.call(db, report_id: id, target_account_id:, status_ids: Array(status_ids))
      Admin::ActionLog.for_display(db, rows)
    end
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

    persist_assigned_association(:account, :account_id)
    persist_assigned_association(:target_account, :target_account_id)
    persist_assigned_association(:action_taken_by_account, :action_taken_by_account_id)
    persist_assigned_association(:assigned_account, :assigned_account_id)
    persist_assigned_association(:application, :application_id)

    now = Time.now.utc
    was_new = new_record?
    binds = {
      action_taken_at:, category: self[:category].to_i, comment: comment.to_s,
      forwarded: forwarded?, rule_ids: self[:rule_ids], status_ids: Array(self[:status_ids]).map(&:to_i),
      uri:, updated_at: now, account_id:, action_taken_by_account_id:, application_id:,
      assigned_account_id:, target_account_id:,
    }
    row = if was_new
            # The report and its collection evidence must commit together.
            ApplicationRecord.transaction(requires_new: true) do
              inserted = self.class.write(INSERT_LABEL) do |db|
                ReportQueries::Insert.call(db, **binds, created_at: created_at || now)
              end
              Array(@pending_collection_ids).each do |cid|
                CollectionReport.create!(collection_id: cid, report_id: inserted.id)
              end
              inserted
            end
          else
            self.class.write(UPDATE_LABEL) do |db|
              ReportQueries::Update.call(db, **binds, id:)
            end
          end
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find Report with 'id'=#{id.inspect}" unless row

    assign_row(row)
    @pending_collection_ids = nil if was_new
    @collection_ids_cache = nil
    @category_changed = false
    @rule_ids_changed = false
    ApplicationRecord.current_transaction.after_commit { trigger_webhooks(was_new) }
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

    ApplicationRecord.transaction(requires_new: true) do
      ReportNote.delete_for_report(id)
      CollectionReport.delete_for_report(id)
      rows = self.class.read { |db| ReportQueries::ReportNotifications.call(db, report_id: id) }
      rows.each { |row| Notification.from_row(row).destroy }
      delete
    end
  end

  def delete
    return if new_record? || @destroyed

    self.class.write(DELETE_LABEL) { |db| ReportQueries::Delete.call(db, id:) }
    @destroyed = true
    self
  end

  def destroy!
    destroy || raise(Mastodon::Persistence::RecordNotDestroyed, 'Report was not destroyed')
  end

  def reload(*)
    row = self.class.read { |db| ReportQueries::Find.call(db, id:) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find Report with 'id'=#{id.inspect}" unless row

    assign_row(row)
    %i[@account @target_account @assigned_account @action_taken_by_account @application].each do |name|
      remove_instance_variable(name) if instance_variable_defined?(name)
    end
    @collection_ids_cache = nil
    self
  end

  def to_param
    id&.to_s
  end

  def read_attribute_for_serialization(name)
    public_send(name)
  end

  def ==(other)
    other.instance_of?(self.class) && !id.nil? && other.id == id
  end
  alias eql? ==

  def hash
    [self.class, id].hash
  end

  private

  def change_collection_evidence!
    now = Time.now.utc
    ApplicationRecord.transaction(requires_new: true) do
      # Touch first to serialize edits to links of the same report, including
      # when it does not have any links yet. No whole-report update is needed.
      count = self.class.write(TOUCH_LABEL) { |db| ReportQueries::Touch.call(db, id:, updated_at: now) }
      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Report with 'id'=#{id.inspect}" if count.zero?

      yield CollectionReport.links_for_report(id)
    end
    @collection_ids_cache = nil
    self.updated_at = now
    ApplicationRecord.current_transaction.after_commit { trigger_webhooks(false) }
    self
  end

  def write_review_change!(statement, **binds)
    row = self.class.write(statement.name) do |db|
      statement.call(db, id:, updated_at: Time.now.utc, **binds)
    end
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find Report with 'id'=#{id.inspect}" unless row

    assign_row(row)
    mark_persisted!
    ApplicationRecord.current_transaction.after_commit { trigger_webhooks(false) }
    self
  end

  def normalize_category_value(value)
    return value if value.is_a?(Integer) && CATEGORIES.value?(value)
    return CATEGORIES[value.to_s] if CATEGORIES.key?(value.to_s)

    raise ArgumentError, "'#{value}' is not a valid category"
  end

  def mark_persisted!
    @new_record = false
    @category_changed = false
    @rule_ids_changed = false
  end

  def assign_row(row)
    attrs = row.to_h.transform_keys(&:to_s)
    attrs['rule_ids'] = attrs['rule_ids'] ? Array(attrs['rule_ids']).map(&:to_i) : nil
    attrs['status_ids'] = Array(attrs['status_ids']).map(&:to_i)
    self[:action_taken_at] = attrs['action_taken_at']
    self[:category] = attrs['category'].to_i
    self[:comment] = attrs['comment'].to_s
    self[:forwarded] = attrs['forwarded']
    self[:rule_ids] = attrs['rule_ids']
    self[:status_ids] = attrs['status_ids']
    self[:uri] = attrs['uri']
    self[:created_at] = attrs['created_at']
    self[:updated_at] = attrs['updated_at']
    self[:account_id] = attrs['account_id']
    self[:action_taken_by_account_id] = attrs['action_taken_by_account_id']
    self[:application_id] = attrs['application_id']
    self[:assigned_account_id] = attrs['assigned_account_id']
    self[:target_account_id] = attrs['target_account_id']
    self.id = attrs['id']
    @new_record = false
    @destroyed = false
  end

  def validate_rule_ids_absence
    return unless (category_changed? || rule_ids_changed?) && !violation?

    errors.add(:rule_ids, :present) if rule_ids.present?
  end

  def validate_rule_ids
    return unless (category_changed? || rule_ids_changed?) && violation?

    ids = Array(rule_ids).map(&:to_i)
    errors.add(:rule_ids, I18n.t('reports.errors.invalid_rules')) unless Rule.with_discarded.where(id: ids).size == ids.size
  end

  def valid?(context = nil)
    if new_record? && uri.nil? && local?
      self.uri = ActivityPub::TagManager.instance.generate_uri_for(self)
    end
    super
  end

  def trigger_webhooks(created)
    event = created ? 'report.created' : 'report.updated'
    TriggerWebhookWorker.perform_async(event, 'Report', id)
  rescue StandardError => e
    Rails.logger.warn("report webhook trigger failed: #{e.class}: #{e.message}")
  end

  public :valid?
end
