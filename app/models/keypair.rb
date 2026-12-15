# frozen_string_literal: true

require 'active_record/encryption'

class Keypair
  extend PlainModelTransaction
  include ActiveModel::Model
  include ActiveModel::Attributes
  include JsonLdHelper

  TYPES = { 'rsa' => 0, 'ed25519' => 1, 'ml-dsa-44' => 2 }.freeze
  COLUMN_NAMES = %w(id account_id created_at expires_at local_fragment private_key public_key revoked type uri updated_at).freeze
  SCOPE_ORDER_PARTS = %i(by_id_asc by_id_desc).freeze

  class EnumType < ActiveModel::Type::Value
    def cast(value)
      return nil if value.nil?

      if value.is_a?(Integer)
        TYPES.key(value) || value
      else
        value.to_s
      end
    end
  end

  class PreloadedAssociation
    attr_reader :name

    def initialize(name)
      @name = name
      @loaded = false
      @target = nil
    end

    def target = @target
    def target=(value)
      @loaded = true
      @target = value
    end
    def loaded? = @loaded
    def loaded! = @loaded = true
    def set_inverse_instance(record) = record
    def set_strict_loading(record) = record
    def klass = nil
    def reflection = nil
    def mark_unloaded
      @loaded = false
      @target = nil
    end
  end

  class Collection
    include Enumerable

    attr_reader :conditions

    def initialize(parts: [], binds: {}, conditions: {}, rows: nil)
      @parts = parts.dup
      @binds = binds.dup
      @conditions = conditions.dup
      @rows = rows
    end

    def where(conditions = nil)
      return self if conditions.nil? || conditions.empty?

      dup_collection.tap { |c| c.send(:apply_conditions, conditions) }
    end

    def not(conditions = nil)
      dup_collection.tap { |c| c.send(:apply_negated_conditions, conditions || {}) }
    end

    def usable
      dup_collection.tap { |c| c.parts << :usable }
    end

    def unexpired
      dup_collection.tap { |c| c.parts << :unexpired }
    end

    def order(ordering)
      dup_collection.tap do |c|
        h = ordering.is_a?(Hash) ? ordering : { ordering => :asc }
        raise NotImplementedError, 'multi-column Keypair order is not supported' unless h.size == 1

        column, direction = h.first
        raise NotImplementedError, "unsupported Keypair order #{ordering.inspect}" unless column.to_sym == :id

        c.parts.reject! { |p| SCOPE_ORDER_PARTS.include?(p) }
        c.parts << (direction.to_s.downcase == 'desc' ? :by_id_desc : :by_id_asc)
      end
    end

    def limit(value)
      dup_collection.tap do |c|
        c.parts << :limit
        c.binds[:limit] = value.to_i
      end
    end

    def offset(value)
      dup_collection.tap do |c|
        c.parts << :offset
        c.binds[:offset] = value.to_i
      end
    end

    def each(&block) = to_a.each(&block)
    def to_a
      @rows ||= self.class.load_rows(@parts, @binds)
    end
    alias to_ary to_a
    alias all to_a
    alias load to_a
    def empty? = to_a.empty?
    def any?(*args, &block) = to_a.any?(*args, &block)
    def none?(*args, &block) = to_a.none?(*args, &block)
    def size = to_a.size
    alias length size
    def count(*args, &block) = args.empty? && !block ? to_a.size : to_a.count(*args, &block)
    def first(*) = to_a.first(*)
    def last = to_a.last
    def find_each(&block) = to_a.each(&block)
    def pluck(*columns) = to_a.map { |r| columns.size == 1 ? r.public_send(columns.first) : columns.map { |c| r.public_send(c) } }
    def ids = pluck(:id)
    def exists?(*args, &block) = args.empty? && !block ? any? : to_a.any?(*args, &block)

    def find(id)
      cast = Integer(id.to_s, 10)
      record = to_a.find { |r| r.id == cast }
      return record if record

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Keypair with 'id'=#{id.inspect}"
    rescue ArgumentError, TypeError
      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Keypair with 'id'=#{id.inspect}"
    end

    def find_by(conditions)
      where(conditions).first
    end

    def find_by!(conditions)
      find_by(conditions) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Keypair")
    end

    def <<(record)
      record = Keypair.new(record) unless record.is_a?(Keypair)
      account_id = @conditions[:account_id]
      record.account_id ||= account_id if account_id
      record.save!
      self
    end
    alias push <<

    def concat(records)
      records.each { |record| self << record }
      self
    end

    def build(attributes = {})
      attrs = @conditions.merge(attributes)
      Keypair.new(attrs)
    end

    def create(attributes = {})
      record = build(attributes)
      record.save
      record
    end

    def create!(attributes = {})
      record = build(attributes)
      record.save!
      record
    end

    def upsert_all(entries, unique_by: nil)
      raise NotImplementedError, "unsupported Keypair upsert unique_by #{unique_by.inspect}" unless unique_by == :uri

      account_id = @conditions[:account_id]
      raise ArgumentError, 'Keypair upsert_all requires account_id scope' if account_id.nil?

      now = Time.current.floor(6)
      Keypair.write do |db|
        entries.each do |entry|
          attrs = entry.transform_keys(&:to_sym)
          KeypairQueries::UpsertRemote.call(
            db,
            account_id: account_id,
            created_at: now,
            expires_at: attrs[:expires_at],
            local_fragment: attrs[:local_fragment],
            private_key_ciphertext: nil,
            public_key: attrs[:public_key],
            revoked: !!attrs[:revoked],
            type: Keypair.type_value_for(attrs[:type]),
            uri: attrs[:uri],
            updated_at: now
          )
        end
      end
    end

    def delete_all
      ids = self.ids
      return 0 if ids.empty?

      Keypair.write { |db| KeypairQueries::DeleteByIds.call(db, ids: ids) }
      @rows = []
      ids.size
    end

    def destroy_all
      to_a.each(&:destroy)
      0
    end

    def ==(other) = to_a == (other.respond_to?(:to_a) ? other.to_a : other)

    def self.load_rows(parts, binds)
      binds = binds.dup
      binds[:now] ||= Time.now.utc if parts.any? { |p| %i(unexpired usable).include?(p) }
      rows = Keypair.read do |db|
        KeypairQueries::Collection.variant(*parts.uniq).call(db, **binds)
      end
      rows.map { |row| Keypair.instantiate(row.attributes) }
    end

    protected

    attr_reader :parts, :binds

    private

    def dup_collection
      self.class.new(parts: @parts, binds: @binds, conditions: @conditions, rows: @rows)
    end

    def apply_conditions(conditions)
      conditions.each do |key, value|
        case key.to_sym
        when :id
          if value.nil?
            parts << :id_null
          elsif value.is_a?(Array)
            parts << :ids
            binds[:ids] = value.map(&:to_i)
          else
            parts << :id
            binds[:id] = value.to_i
          end
        when :account_id
          if value.nil?
            parts << :id_null
          elsif value.is_a?(Array)
            parts << :account_ids
            binds[:account_ids] = value.map(&:to_i)
          else
            parts << :account_id
            binds[:account_id] = value.to_i
          end
        when :account
          parts << :account_id
          binds[:account_id] = value.respond_to?(:id) ? value.id : value.to_i
        when :uri
          raise NotImplementedError, 'Keypair uri nil filter is not supported' if value.nil?

          parts << :uri
          binds[:uri] = value
        when :type
          parts << :type
          binds[:type] = Keypair.type_value_for(value)
        when :local_fragment
          parts << :local_fragment
          binds[:local_fragment] = value
        else
          raise NotImplementedError, "unsupported Keypair filter #{key}"
        end
      end
      @conditions.merge!(conditions.transform_keys(&:to_sym))
      @rows = nil
    end

    def apply_negated_conditions(conditions)
      conditions.each do |key, value|
        case key.to_sym
        when :uri
          if value.is_a?(Array)
            parts << :uris_not
            binds[:uris] = value.map(&:to_s)
          else
            parts << :uri_not
            binds[:uri] = value.to_s
          end
        else
          raise NotImplementedError, "unsupported negated Keypair filter #{key}"
        end
      end
      @rows = nil
    end
  end

  attribute :id, :integer, limit: 8
  attribute :account_id, :integer, limit: 8
  attribute :created_at, :datetime
  attribute :expires_at, :datetime
  attribute :local_fragment, :string
  attribute :private_key, :string
  attribute :public_key, :string
  attribute :revoked, :boolean, default: false
  attribute :type, EnumType.new
  attribute :uri, :string
  attribute :updated_at, :datetime

  class << self
    def table_name = 'keypairs'
    def i18n_scope = :activerecord
    def model_name = @model_name ||= ActiveModel::Name.new(self, nil, 'Keypair')
    def column_names = COLUMN_NAMES
    def ignored_columns = []
    def primary_key = 'id'

    def current_scope = nil
    def global_current_scope = nil
    def default_scopes? = false
    def scope_attributes? = false

    def instantiate(attributes)
      return if attributes.nil?

      attrs = attributes.respond_to?(:to_h) ? attributes.to_h : attributes
      record = allocate
      record.send(:init_from_row, attrs.transform_keys(&:to_s))
      record
    end

    def read(&block)
      Account.translate_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end

    def write(&block)
      Account.translate_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end

    def type_value_for(value)
      return nil if value.nil?
      return value if value.is_a?(Integer)

      TYPES.fetch(value.to_s) { raise ArgumentError, "unknown Keypair type #{value.inspect}" }
    end

    def encryption_type
      @encryption_type ||= begin
        unless ActiveRecord::Encryption.config.has_primary_key?
          ActiveRecord::Encryption.configure(
            primary_key: ENV.fetch('ACTIVE_RECORD_ENCRYPTION_PRIMARY_KEY'),
            deterministic_key: ENV.fetch('ACTIVE_RECORD_ENCRYPTION_DETERMINISTIC_KEY'),
            key_derivation_salt: ENV.fetch('ACTIVE_RECORD_ENCRYPTION_KEY_DERIVATION_SALT'),
            support_sha1_for_non_deterministic_encryption: true
          )
        end
        scheme = ActiveRecord::Encryption::Scheme.new
        scheme.previous_schemes = ActiveRecord::Encryption.config.previous_schemes.filter_map do |previous_scheme|
          scheme.merge(previous_scheme) if scheme.compatible_with?(previous_scheme)
        end
        ActiveRecord::Encryption::EncryptedAttributeType.new(scheme: scheme, cast_type: ActiveModel::Type::String.new)
      end
    end

    def find(id)
      cast = cast_id(id)
      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Keypair with 'id'=#{id.inspect}" unless cast

      row = read { |db| KeypairQueries::Find.call(db, id: cast) }
      return instantiate(row.attributes) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Keypair with 'id'=#{id.inspect}"
    end

    def find_owned_by_uri(account_id, uri)
      return unless account_id && uri

      row = read { |db| KeypairQueries::FindOwnedByUri.call(db, account_id:, uri:) }
      instantiate(row&.attributes)
    end

    def first_for_account(account_id)
      return unless account_id

      row = read { |db| KeypairQueries::FirstForAccount.call(db, account_id:) }
      instantiate(row&.attributes)
    end

    def first_usable_for_account(account_id, type: nil)
      return unless account_id

      row = read do |db|
        KeypairQueries::FirstUsableForAccount.call(db, account_id:, type: type_value_for(type), now: Time.now.utc)
      end
      instantiate(row&.attributes)
    end

    def find_by(attributes)
      return nil if attributes.nil?

      attrs = attributes.transform_keys(&:to_sym)
      if attrs.size == 1 && attrs.key?(:uri)
        value = attrs[:uri]
        return nil if value.nil?

        row = read { |db| KeypairQueries::FindByUri.call(db, uri: value) }
        return row && instantiate(row.attributes)
      end
      where(attrs).first
    end

    def find_by!(attributes)
      find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Keypair")
    end

    def where(conditions = nil)
      Collection.new.where(conditions)
    end

    def all
      Collection.new
    end

    def unexpired
      Collection.new(parts: [:unexpired], binds: { now: Time.now.utc })
    end

    def usable
      Collection.new(parts: [:usable], binds: { now: Time.now.utc })
    end

    def count(conditions = nil)
      return where(conditions).count unless conditions.nil?

      read { |db| KeypairQueries::Count.call(db) }
    end

    def create(attributes = nil)
      record = new(attributes)
      record.save
      record
    end

    def create!(attributes = nil)
      record = new(attributes)
      record.save!
      record
    end

    def from_keyid(uri)
      return if uri.blank?

      keypair = find_by(uri: uri)
      return keypair unless keypair.nil?

      account = ActivityPub::TagManager.instance.uri_to_actor(uri)
      return if account&.public_key.blank?

      from_legacy_account(account, uri: uri)
    end

    def from_legacy_account(account, uri: nil)
      Keypair.new(
        account:,
        uri: uri.presence || ActivityPub::TagManager.instance.key_uri_for(account),
        public_key: account.public_key,
        private_key: nil,
        type: :rsa
      )
    end

    def from_worker_arg(account, private_key_pem_or_hash)
      if private_key_pem_or_hash.is_a?(String)
        Keypair.new(
          account:,
          private_key: private_key_pem_or_hash,
          local_fragment: '#main-key',
          type: :rsa
        )
      else
        Keypair.new(
          account:,
          private_key: private_key_pem_or_hash['private_key'],
          public_key: private_key_pem_or_hash['public_key'],
          uri: private_key_pem_or_hash['uri'],
          local_fragment: private_key_pem_or_hash['local_fragment'],
          type: private_key_pem_or_hash['type']
        )
      end
    end

    private

    def cast_id(value)
      return value if value.is_a?(Integer)
      return nil if value.nil?

      Integer(value.to_s, 10)
    rescue ArgumentError, TypeError
      nil
    end
  end

  validates :account_id, presence: true
  validates :type, inclusion: { in: TYPES.keys }
  validates :public_key, presence: true
  validate :validate_account_and_uri
  validate :validate_private_key_presence
  validate :validate_uri_uniqueness
  validate :validate_local_fragment_uniqueness

  def initialize(attributes = nil)
    @new_record = true
    @destroyed = false
    @preloaded = {}
    @saved_changes = {}
    super()
    @original_attributes = current_attributes
    assign_attributes(attributes) if attributes
  end

  def init_from_row(attributes)
    initialize
    @new_record = false
    @destroyed = false
    @preloaded = {}
    @saved_changes = {}
    attributes.each do |key, value|
      next unless COLUMN_NAMES.include?(key)

      if key == 'private_key'
        self[:private_key] = value.nil? ? nil : self.class.encryption_type.deserialize(value)
      else
        self[key] = value
      end
    end
    @original_attributes = current_attributes
    self
  end
  private :init_from_row

  def [](attribute) = @attributes.fetch_value(attribute.to_s)
  def []=(attribute, value)
    @attributes.write_from_user(attribute.to_s, value)
  end

  def current_attributes = COLUMN_NAMES.index_with { |name| self[name] }
  def attributes = current_attributes
  def has_attribute?(name) = COLUMN_NAMES.include?(name.to_s)
  def read_attribute_for_serialization(name)
    public_send(name)
  end

  def new_record? = @new_record
  def persisted? = !(@new_record || @destroyed)
  def destroyed? = @destroyed
  def readonly? = false
  def strict_loading? = false
  def marked_for_destruction? = false

  def changes
    baseline = @original_attributes || {}
    current_attributes.each_with_object({}) { |(k, v), out| out[k] = [baseline[k], v] unless baseline[k] == v }
  end
  def changed? = changes.any?
  def has_changes_to_save? = changed?
  def changed_attribute_names_to_save = changes.keys.map(&:to_sym)

  def association(name)
    raise ArgumentError, "unsupported Keypair association #{name}" unless name.to_sym == :account

    @preloaded ||= {}
    @preloaded[:account] ||= PreloadedAssociation.new(:account)
  end

  def account
    assoc = association(:account)
    return assoc.target if assoc.loaded?

    record = account_id ? Account.find_by(id: account_id) : nil
    assoc.target = record
    record
  end

  def account=(record)
    self.account_id = record&.id
    association(:account).target = record
  end
  alias actor account

  def rsa? = type == 'rsa'
  def ed25519? = type == 'ed25519'
  def revoked? = !!self[:revoked]

  def expires?
    !expires_at.nil?
  end

  def expires_in
    return @expires_in if defined?(@expires_in)
    return nil if expires_at.nil? || created_at.nil?

    (expires_at - created_at).to_i
  end

  def expires_in=(interval)
    self.expires_at = interval.present? ? interval.to_i.seconds.from_now : nil
    @expires_in = interval
  end

  def expired?
    expires? && expires_at < Time.now.utc
  end

  def expire!
    update!(expires_at: Time.current)
  end

  def usable?
    !revoked? && !expired?
  end

  def full_uri
    return ActivityPub::TagManager.instance.uri_for(account) + local_fragment if local_fragment.present?

    uri
  end

  def keypair
    @keypair ||= begin
      case type
      when 'rsa'
        OpenSSL::PKey::RSA.new(private_key || public_key)
      when 'ed25519', 'ml-dsa-44'
        OpenSSL::PKey.read(private_key || public_key)
      end
    end
  end

  def linzer_public_key
    @linzer_public_key ||= begin
      case type
      when 'rsa'
        Linzer.new_rsa_v1_5_sha256_public_key(public_key)
      when 'ed25519'
        Linzer.new_ed25519_public_key(public_key)
      when 'ml-dsa-44'
        Linzer.new_ml_dsa_44_key(public_key)
      end
    end
  end

  def linzer_private_key
    @linzer_private_key ||= begin
      case type
      when 'rsa'
        Linzer.new_rsa_v1_5_sha256_key(private_key, full_uri)
      when 'ed25519'
        Linzer.new_ed25519_key(private_key, full_uri)
      end
    end
  end

  def save(**options)
    return false unless options[:validate] == false || valid?(new_record? ? :create : :update)

    @new_record ? insert_record : update_record
  end

  def save!(**options)
    raise Mastodon::Persistence::RecordInvalid, self unless save(**options)

    true
  end

  def update(attributes = {})
    assign_attributes(attributes)
    save
  end

  def update!(attributes = {})
    assign_attributes(attributes)
    save!
  end

  def update_attribute(name, value)
    public_send(:"#{name}=", value)
    save(validate: false)
  end

  def reload
    return self if new_record?

    row = self.class.read { |db| KeypairQueries::Find.call(db, id: id) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find Keypair with 'id'=#{id.inspect}" unless row

    init_from_row(row.attributes.to_h.transform_keys(&:to_s))
    self
  end

  def destroy
    return false if @destroyed

    self.class.write { |db| KeypairQueries::Delete.call(db, id: id) }
    @destroyed = true
    true
  end
  alias destroy! destroy

  def ==(other) = other.instance_of?(self.class) && id.present? && other.id == id
  alias eql? ==
  def hash = id.nil? ? object_id.hash : [self.class, id].hash

  private

  def validate_account_and_uri
    record = account
    if record.nil?
      errors.add(:account, :blank)
      return
    end

    if record.remote?
      errors.add(:uri, :blank) if uri.blank?
      errors.add(:local_fragment, :present) if local_fragment.present?
      errors.add(:uri, :cross_origin) if uri.present? && non_matching_uri_hosts?(uri, record.uri)
    else
      errors.add(:uri, :present) if uri.present?
      errors.add(:local_fragment, :blank) if local_fragment.blank?
      errors.add(:local_fragment, :invalid) if local_fragment.present? && !local_fragment.match?(/\A#[A-Z0-9-]+\Z/i)
    end
  end

  def validate_private_key_presence
    record = account
    return if record.nil?

    if record.local?
      errors.add(:private_key, :blank) if private_key.blank?
    elsif private_key.present?
      errors.add(:private_key, :present)
    end
  end

  def validate_uri_uniqueness
    record = account
    return unless record&.remote? && uri.present?

    exists = self.class.read do |db|
      if persisted? && id
        KeypairQueries::ExistsUri.variant(:except_id).call(db, uri: uri, id: id)
      else
        KeypairQueries::ExistsUri.call(db, uri: uri)
      end
    end
    errors.add(:uri, :taken) if exists
  end

  def validate_local_fragment_uniqueness
    record = account
    return unless record&.local? && local_fragment.present?

    exists = self.class.read do |db|
      if persisted? && id
        KeypairQueries::ExistsLocalFragment.variant(:except_id).call(db, account_id: account_id, local_fragment: local_fragment, id: id)
      else
        KeypairQueries::ExistsLocalFragment.call(db, account_id: account_id, local_fragment: local_fragment)
      end
    end
    errors.add(:local_fragment, :taken) if exists
  end

  def encrypted_private_key
    private_key.nil? ? nil : self.class.encryption_type.serialize(private_key)
  end

  def insert_record
    self.created_at ||= Time.current.floor(6)
    self.updated_at ||= Time.current.floor(6)
    binds = insert_binds
    row = self.class.write do |db|
      if id.present?
        KeypairQueries::InsertWithId.call(db, **binds.merge(id: id))
      else
        KeypairQueries::Insert.call(db, **binds)
      end
    end
    self.id = row.id
    self.created_at = row.created_at
    self.updated_at = row.updated_at
    @original_attributes = current_attributes
    @new_record = false
    @destroyed = false
    true
  end

  def update_record
    self.updated_at = Time.current.floor(6)
    row = self.class.write do |db|
      KeypairQueries::UpdateAll.call(db, **update_binds.merge(id: id, updated_at: updated_at))
    end
    self.updated_at = row&.updated_at || updated_at
    @original_attributes = current_attributes
    @new_record = false
    true
  end

  def insert_binds
    {
      account_id: account_id,
      created_at: created_at,
      expires_at: expires_at,
      local_fragment: local_fragment,
      private_key_ciphertext: encrypted_private_key,
      public_key: public_key,
      revoked: revoked?,
      type: self.class.type_value_for(type),
      uri: uri,
      updated_at: updated_at,
    }
  end

  def update_binds
    {
      account_id: account_id,
      expires_at: expires_at,
      local_fragment: local_fragment,
      private_key_ciphertext: encrypted_private_key,
      public_key: public_key,
      revoked: revoked?,
      type: self.class.type_value_for(type),
      uri: uri,
    }
  end
end
