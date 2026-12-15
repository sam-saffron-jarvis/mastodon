# frozen_string_literal: true

# == Schema Information
#
# Table name: backups
#
#  id                :bigint(8)        not null, primary key
#  dump_content_type :string
#  dump_file_name    :string
#  dump_file_size    :bigint(8)
#  dump_updated_at   :datetime
#  processed         :boolean          default(FALSE), not null
#  created_at        :datetime         not null
#  updated_at        :datetime         not null
#  user_id           :bigint(8)
#
class Backup
  include StatusGraph::Record

  I = ActiveModel::Type::Integer.new(limit: 8)
  S = ActiveModel::Type::String.new
  B = ActiveModel::Type::Boolean.new
  T = StatusGraph::Record::TimeType.new

  attribute :id, I
  attribute :dump_content_type, S
  attribute :dump_file_name, S
  attribute :dump_file_size, I
  attribute :dump_updated_at, T
  attribute :processed, B, default: false
  attribute :created_at, T
  attribute :updated_at, T
  attribute :user_id, I

  class Attachment
    class Adapter
      def self.validators
        @validators ||= Paperclip::REQUIRED_VALIDATORS.map(&:allocate)
      end

      def initialize(backup)
        @backup = backup
      end

      def id
        @backup.id
      end

      def instance_read(key)
        @backup.public_send("dump_#{key}")
      end

      def instance_write(key, value)
        @backup.public_send("dump_#{key}=", value)
      end
    end

    %w(dump_file_name dump_content_type dump_file_size dump_updated_at).each do |attr|
      Adapter.define_method(attr) { @backup.public_send(attr) }
      Adapter.define_method(:"#{attr}=") { |value| @backup.public_send(:"#{attr}=", value) }
    end

    def initialize(backup)
      @backup = backup
    end

    def paperclip
      @paperclip ||= begin
        adapter = Adapter.new(@backup)
        options = Paperclip::Attachment.default_options.merge(path: ':prefix_url:class/:attachment/:id_partition/:style/:filename')
        Paperclip::Attachment.new(:dump, adapter, options)
      rescue StandardError
        nil
      end
    end

    def assign(io)
      return if io.nil?

      @pending_io = io
      @backup.dump_file_name = io.original_filename if io.respond_to?(:original_filename)
      @backup.dump_content_type = io.content_type if io.respond_to?(:content_type)
      @backup.dump_file_size = io.size if io.respond_to?(:size)
      @backup.dump_updated_at = Time.current.floor(6)
      paperclip.assign(io) if paperclip
    end

    def save
      paperclip.save unless paperclip.nil? || paperclip.queued_for_write.empty?
    rescue StandardError => e
      Rails.logger.warn("backup attachment save failed: #{e.class}: #{e.message}")
    end

    def destroy
      begin
        paperclip&.destroy
      rescue StandardError
        nil
      end
    end

    def url(style = :original)
      paperclip&.url(style)
    end

    def path(style = :original)
      paperclip&.path(style) || ''
    end

    def default_url = paperclip&.default_url
    def styles = paperclip ? paperclip.styles : { original: {} }
    def style_name_as_path(style) = paperclip&.style_name_as_path(style) || "dump/#{style}/#{@backup.dump_file_name}"
    def content_type = @backup.dump_content_type
    def queued_for_write = paperclip ? paperclip.queued_for_write : {}
    def blank? = @backup.dump_file_name.blank? && @pending_io.nil?
    def present? = !blank?
    def exists? = !@backup.dump_file_name.blank?
    def assigned? = present?
    def instance_read(key) = @backup.public_send("dump_#{key}")
    def instance_write(key, value) = @backup.public_send("dump_#{key}=", value)
  end

  class << self
    def table_name = 'backups'
    def primary_key = 'id'
    def column_names = %w(id dump_content_type dump_file_name dump_file_size dump_updated_at processed created_at updated_at user_id)
    def ignored_columns = []
    def connection_pool = ApplicationRecord.connection_pool
    def current_scope = nil
    def global_current_scope = nil
    def default_scopes? = false
    def reflect_on_association(_name) = nil
    def unscoped = all

    def instantiate(attributes = {})
      record = new(attributes || {})
      record.send(:mark_persisted)
      record
    end

    def from_row(row)
      instantiate(
        id: row.id, dump_content_type: row.dump_content_type,
        dump_file_name: row.dump_file_name, dump_file_size: row.dump_file_size,
        dump_updated_at: row.dump_updated_at, processed: row.processed,
        created_at: row.created_at, updated_at: row.updated_at, user_id: row.user_id
      )
    end

    def all
      Collection.new
    end

    def where(attributes = nil, **keywords)
      Collection.new.tap { |c| c.apply_where((attributes || {}).merge(keywords)) }
    end

    def recent_for_user?(user_id, since:)
      read { |db| BackupQueries::RecentForUser.call(db, user_id:, since:) }
    end

    def before(time)
      Collection.new.tap { |c| c.before!(time) }
    end

    def find(id)
      cast = cast_id(id)
      row = (read { |db| BackupQueries::Find.call(db, id: cast) } if cast)
      return from_row(row) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Backup with 'id'=#{id.inspect}"
    end

    def find_by(attributes = nil, **keywords)
      where((attributes || {}).merge(keywords)).first
    end

    def count
      read { |db| BackupQueries::Count.call(db) }
    end

    def sum(column = nil)
      raise ArgumentError, "unsupported Backup.sum column #{column.inspect}" unless column.to_s == 'dump_file_size'

      read { |db| BackupQueries::SumDumpFileSize.call(db) }
    end

    def create(attributes = nil, **kwargs)
      record = new(attributes, **kwargs)
      record.save
      record
    end

    def create!(attributes = nil, **kwargs)
      record = new(attributes, **kwargs)
      record.save!
      record
    end
  end

  class Collection
    include Enumerable

    def initialize(filters = {}, excluded_ids = [])
      @filters = filters
      @excluded_ids = excluded_ids
      @created_before = nil
      @loaded = nil
    end

    def apply_where(attributes)
      attrs = (attributes.respond_to?(:to_h) ? attributes.to_h : {}).symbolize_keys
      attrs.each do |key, value|
        case key
        when :user, :user_id
          @filters[:user_id] = value.respond_to?(:id) ? value.id : value
        when :id
          @filters[:id] = value
        else
          raise ArgumentError, "Unsupported Backup condition: #{key}"
        end
      end
      @loaded = nil
      self
    end

    def where(attributes = nil, **keywords)
      apply_where((attributes || {}).merge(keywords))
    end

    def not(attributes = nil, **keywords)
      attrs = (attributes || {}).merge(keywords).to_h.symbolize_keys
      raise ArgumentError, "Unsupported Backup negation: #{attrs.inspect}" unless attrs.keys == [:id]

      copy = dup_collection
      copy.instance_variable_set(:@excluded_ids, Array(attrs[:id]).map(&:to_i))
      copy.instance_variable_set(:@loaded, nil)
      copy
    end
    alias where_not not

    def before!(time)
      @created_before = time
      @loaded = nil
      self
    end

    def includes(*)
      self
    end

    def to_a
      @loaded ||= begin
        if @filters.key?(:id)
          ids = Array(@filters[:id]).map(&:to_i)
          ids.flat_map do |id|
            row = Backup.read { |db| BackupQueries::Find.call(db, id: id) }
            row ? [Backup.from_row(row)] : []
          end
        else
          rows = Backup.read do |db|
            BackupQueries::Rows.call(
              db, user_id: @filters[:user_id]&.to_i, id: nil,
                  created_before: @created_before
            )
          end
          rows.map { |row| Backup.from_row(row) }.reject { |record| @excluded_ids.include?(record.id) }
        end
      end
    end
    alias to_ary to_a

    def each(&block) = block ? to_a.each(&block) : to_a.each
    def empty? = to_a.empty?
    def any?(&block) = block ? to_a.any?(&block) : to_a.any?
    def size = to_a.size
    alias length size
    def count(*args, &block) = args.empty? && !block ? to_a.size : to_a.count(*args, &block)
    def first = to_a.first
    def last = to_a.last
    def map(&block) = to_a.map(&block)
    def find_each(&block) = to_a.each(&block)
    def find(id)
      where(id: id).first || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Backup with 'id'=#{id.inspect}")
    end
    def find_by(attributes = nil, **keywords) = where((attributes || {}).merge(keywords)).first
    def create(attributes = nil, **kwargs)
      attrs = (attributes || {}).merge(kwargs).to_h.symbolize_keys
      attrs[:user_id] ||= @filters[:user_id]
      record = Backup.new(attrs)
      record.save
      record
    end
    def create!(attributes = nil, **kwargs)
      attrs = (attributes || {}).merge(kwargs).to_h.symbolize_keys
      attrs[:user_id] ||= @filters[:user_id]
      record = Backup.new(attrs)
      record.save!
      record
    end
    def destroy_all
      to_a.each(&:destroy)
      self
    end
    def delete_all
      Backup.write do |db|
        BackupQueries::DeleteWhere.call(
          db, user_id: @filters[:user_id]&.to_i,
              id: @filters[:id]&.to_i, created_before: @created_before
        )
      end
      @loaded = []
      self
    end
    def in_batches(of: 1000)
      return self unless block_given?

      to_a.each_slice(of) { |slice| yield self.class.new.tap { |c| c.instance_variable_set(:@loaded, slice) } }
      self
    end
    def ==(other) = to_a == (other.respond_to?(:to_a) ? other.to_a : other)
    alias eql? ==
    def hash = to_a.hash
    def inspect = to_a.inspect

    private

    def dup_collection
      copy = self.class.new(@filters.dup, @excluded_ids.dup)
      copy.before!(@created_before) if @created_before
      copy
    end
  end

  attr_writer :user

  def user
    return @user if defined?(@user) && @user
    return nil if user_id.nil?

    @user = User.find_by(id: user_id)
  end

  def user=(value)
    @user = value
    self.user_id = value&.id
  end

  def dump
    attachment = (@dump ||= Attachment.new(self))
    attachment.paperclip || attachment
  end

  def dump=(io)
    dump.assign(io)
  end

  def processed? = !!processed

  def save(validate: true)
    if @user && @user.respond_to?(:new_record?) && @user.new_record? && user_id.nil?
      @user.save!
      self.user_id = @user.id
    end
    return false if validate && !valid?

    @new_record ? insert_record : update_record
    true
  end

  def save!
    raise Mastodon::Persistence::RecordInvalid, self unless save

    true
  end

  def update(attributes = {})
    assign_attributes(attributes)
    save
  end

  def update!(attributes = {})
    assign_attributes(attributes)
    save!
    self
  end

  def destroy
    if persisted?
      dump.destroy
      self.class.write { |db| BackupQueries::Delete.call(db, id: id) }
    end
    mark_destroyed
    self
  end

  def destroy!
    destroy
  end

  def reload
    row = self.class.read { |db| BackupQueries::Find.call(db, id: id) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find Backup with 'id'=#{id.inspect}" unless row

    assign_row(row)
    mark_persisted
    self
  end

  private

  def assign_row(row)
    self.id = row.id
    self.dump_content_type = row.dump_content_type
    self.dump_file_name = row.dump_file_name
    self.dump_file_size = row.dump_file_size
    self.dump_updated_at = row.dump_updated_at
    self.processed = row.processed
    self.created_at = row.created_at
    self.updated_at = row.updated_at
    self.user_id = row.user_id
  end

  def insert_record
    now = Time.current.floor(6)
    self.created_at ||= now
    self.updated_at = now
    row = self.class.write do |db|
      BackupQueries::Insert.call(
        db, dump_content_type: dump_content_type, dump_file_name: dump_file_name,
            dump_file_size: dump_file_size, dump_updated_at: dump_updated_at,
            processed: processed?, created_at: created_at, updated_at: updated_at,
            user_id: user_id
      )
    end
    assign_row(row)
    dump.save
    mark_persisted
    self
  end

  def update_record
    self.updated_at = Time.current.floor(6)
    row = self.class.write do |db|
      BackupQueries::Update.call(
        db, id: id, dump_content_type: dump_content_type, dump_file_name: dump_file_name,
            dump_file_size: dump_file_size, dump_updated_at: dump_updated_at,
            processed: processed?, user_id: user_id, updated_at: updated_at
      )
    end
    assign_row(row) if row
    dump.save
    self
  end
end
