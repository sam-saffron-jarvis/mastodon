# frozen_string_literal: true

# == Schema Information
#
# Table name: fasp_providers
#
#  id                      :bigint(8)        not null, primary key
#  base_url                :string           not null
#  confirmed               :boolean          default(FALSE), not null
#  contact_email           :string
#  delivery_last_failed_at :datetime
#  fediverse_account       :string
#  name                    :string           not null
#  privacy_policy          :jsonb
#  provider_public_key_pem :string           not null
#  remote_identifier       :string           not null
#  server_private_key_pem  :string           not null
#  sign_in_url             :string
#  created_at              :datetime         not null
#  updated_at              :datetime         not null
#
class Fasp::Provider
  include StatusGraph::Record
  include Fasp::Provider::DebugConcern

  RETRY_INTERVAL = 1.hour

  I = ActiveModel::Type::Integer.new(limit: 8)
  S = ActiveModel::Type::String.new
  B = ActiveModel::Type::Boolean.new
  T = StatusGraph::Record::TimeType.new

  class JsonValueType < ActiveModel::Type::Value
    def cast(value)
      return value unless value.is_a?(String)

      JSON.parse(value)
    rescue JSON::ParserError
      value
    end
  end

  attribute :id, I
  attribute :base_url, S
  attribute :confirmed, B, default: false
  attribute :contact_email, S
  attribute :delivery_last_failed_at, T
  attribute :fediverse_account, S
  attribute :name, S
  attribute :privacy_policy, JsonValueType.new
  attribute :provider_public_key_pem, S
  attribute :remote_identifier, S
  attribute :server_private_key_pem, S
  attribute :sign_in_url, S
  attribute :created_at, T
  attribute :updated_at, T

  validates :name, presence: true
  validates :base_url, presence: true, url: true
  validates :provider_public_key_pem, presence: true
  validates :remote_identifier, presence: true

  class << self
    def table_name = 'fasp_providers'
    def primary_key = 'id'
    def column_names = %w(id base_url confirmed contact_email delivery_last_failed_at fediverse_account name privacy_policy provider_public_key_pem remote_identifier server_private_key_pem sign_in_url created_at updated_at)
    def ignored_columns = []
    def connection_pool = ApplicationRecord.connection_pool
    def current_scope = nil
    def global_current_scope = nil
    def default_scopes? = false
    def reflect_on_association(_name) = nil

    def instantiate(attributes = {})
      record = new(attributes || {})
      record.send(:mark_persisted)
      record.send(:remember_original!)
      record
    end

    def from_row(row)
      instantiate(
        id: row.id, base_url: row.base_url, confirmed: row.confirmed,
        contact_email: row.contact_email, delivery_last_failed_at: row.delivery_last_failed_at,
        fediverse_account: row.fediverse_account, name: row.name,
        privacy_policy: row.privacy_policy, provider_public_key_pem: row.provider_public_key_pem,
        remote_identifier: row.remote_identifier, server_private_key_pem: row.server_private_key_pem,
        sign_in_url: row.sign_in_url, created_at: row.created_at, updated_at: row.updated_at
      )
    end

    def admin_list
      read { |db| FaspProviderQueries::AdminList.call(db) }.map { |row| from_row(row) }
    end

    def all
      Collection.new
    end

    def where(attributes = nil, **keywords)
      Collection.new.tap { |c| c.apply_where((attributes || {}).merge(keywords)) }
    end

    def confirmed
      where(confirmed: true)
    end

    def with_capability(capability_name)
      Collection.new.tap { |c| c.capability_name = capability_name }
    end

    def includes(*)
      all
    end

    def cast_id(value)
      return value if value.is_a?(Integer)
      return nil if value.nil?

      Integer(value.to_s, 10)
    rescue ArgumentError, TypeError
      nil
    end

    def find(id)
      cast = cast_id(id)
      row = (read { |db| FaspProviderQueries::Find.call(db, id: cast) } if cast)
      return from_row(row) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Fasp::Provider with 'id'=#{id.inspect}"
    end

    def find_by(attributes = nil, **keywords)
      attrs = (attributes || {}).merge(keywords).to_h.symbolize_keys
      if attrs.keys == [:id]
        return nil if attrs[:id].nil?

        begin
          find(attrs[:id])
        rescue Mastodon::Persistence::RecordNotFound
          nil
        end
      else
        where(attrs).first
      end
    end

    def find_by!(attributes = nil, **keywords)
      find_by(attributes, **keywords) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Fasp::Provider")
    end

    def count
      read { |db| FaspProviderQueries::Count.call(db) }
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

    def transaction(&block)
      translate_errors { Qsql.source.transaction(connection_owner: ApplicationRecord, &block) }
    end
  end

  class Collection
    include Enumerable

    attr_writer :capability_name

    def initialize
      @filters = {}
      @order = nil
      @capability_name = nil
      @loaded = nil
    end

    def apply_where(attributes)
      attrs = (attributes.respond_to?(:to_h) ? attributes.to_h : {}).symbolize_keys
      attrs.each do |key, value|
        case key
        when :id, :confirmed, :name, :remote_identifier
          @filters[key] = value
        else
          raise ArgumentError, "Unsupported Fasp::Provider condition: #{key}"
        end
      end
      @loaded = nil
      self
    end

    def where(attributes = nil, **keywords)
      apply_where((attributes || {}).merge(keywords))
    end

    def order(ordering)
      @order = ordering.is_a?(Array) ? ordering : [[ordering, :asc]]
      @loaded = nil
      self
    end

    def to_a
      @loaded ||= begin
        if @filters.key?(:id)
          cast = Fasp::Provider.cast_id(@filters[:id])
          row = cast && Fasp::Provider.read { |db| FaspProviderQueries::Find.call(db, id: cast) }
          list = row ? [Fasp::Provider.from_row(row)] : []
        elsif @capability_name
          binds = { capability_name: @capability_name.to_s, confirmed: @filters[:confirmed] }
          rows = Fasp::Provider.read { |db| FaspProviderQueries::WithCapability.call(db, **binds) }
          list = rows.map { |row| Fasp::Provider.from_row(row) }
        else
          rows = Fasp::Provider.read { |db| FaspProviderQueries::Rows.call(db, confirmed: @filters[:confirmed]) }
          list = rows.map { |row| Fasp::Provider.from_row(row) }
        end
        list = list.select { |provider| provider.name == @filters[:name] } if @filters.key?(:name)
        list = list.select { |provider| provider.remote_identifier == @filters[:remote_identifier] } if @filters.key?(:remote_identifier)
        if @order
          list = list.sort do |left, right|
            cmp = 0
            @order.each do |field, direction|
              a = left.public_send(field)
              b = right.public_send(field)
              cmp = if a.nil? && b.nil?
                      0
                    elsif a.nil?
                      -1
                    elsif b.nil?
                      1
                    else
                      a <=> b
                    end
              cmp = -cmp if direction.to_s == 'desc'
              break unless cmp.zero?
            end
            cmp
          end
        end
        list
      end
    end
    alias to_ary to_a

    def each(&block) = block ? to_a.each(&block) : to_a.each
    def empty? = to_a.empty?
    def any?(&block) = block ? to_a.any?(&block) : to_a.any?
    def none? = empty?
    def size = to_a.size
    alias length size
    def count(*args, &block) = args.empty? && !block ? to_a.size : to_a.count(*args, &block)
    def first = to_a.first
    def last = to_a.last
    def map(&block) = to_a.map(&block)
    def select(&block) = to_a.select(&block)
    def find_each(&block) = to_a.each(&block)
    def find(id)
      where(id: id).to_a.first || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Fasp::Provider with 'id'=#{id.inspect}")
    end
    def find_by(attributes = nil, **keywords) = where((attributes || {}).merge(keywords)).first
    def destroy_all
      to_a.each(&:destroy)
      self
    end
    def ==(other) = to_a == (other.respond_to?(:to_a) ? other.to_a : other)
    alias eql? ==
    def hash = to_a.hash
    def inspect = to_a.inspect
  end

  attr_writer :fasp_capabilities

  def initialize(attributes = nil, **kwargs)
    attrs = {}
    (attributes || {}).to_h.each { |key, value| attrs[key.to_s] = value }
    kwargs.each { |key, value| attrs[key.to_s] = value }
    caps = attrs.delete('fasp_capabilities')
    super(attrs)
    self.fasp_capabilities = caps if caps
  end

  def fasp_capabilities
    if defined?(@fasp_capabilities) && @fasp_capabilities
      @fasp_capabilities
    elsif id
      Fasp::Capability.where(fasp_provider_id: id)
    else
      Fasp::Capability::Collection.new
    end
  end

  def fasp_capabilities=(values)
    @fasp_capabilities = Array(values).map do |value|
      if value.is_a?(Fasp::Capability)
        value.fasp_provider = self
        value
      else
        attrs = value.to_h.symbolize_keys
        cap = Fasp::Capability.new(attrs)
        cap.fasp_provider = self
        cap
      end
    end
  end

  def fasp_capabilities_attributes=(attributes)
    attributes.to_h.each_value do |attrs|
      attrs = attrs.to_h.symbolize_keys
      next unless attrs[:id]

      capability = fasp_capabilities.find_by(id: attrs[:id])
      next unless capability

      capability.update!(attrs.except(:id))
    end
  end

  def confirmed? = !!confirmed

  def capability_enabled?(capability_name)
    return false unless confirmed?

    fasp_capabilities.exists?(name: capability_name, enabled: true)
  end

  def enabled_capabilities
    fasp_capabilities.select(&:enabled?).map(&:id)
  end

  def provider_public_key_base64=(string)
    return if string.blank?

    self.provider_public_key_pem =
      OpenSSL::PKey.new_raw_public_key(
        'ed25519',
        Base64.strict_decode64(string)
      ).public_to_pem
  end

  def server_private_key
    @server_private_key ||= OpenSSL::PKey.read(server_private_key_pem)
  end

  def server_public_key_base64
    Base64.strict_encode64(server_private_key.raw_public_key)
  end

  def provider_public_key
    @provider_public_key ||= OpenSSL::PKey.read(provider_public_key_pem)
  end

  def provider_public_key_raw
    provider_public_key.raw_public_key
  end

  def provider_public_key_fingerprint
    OpenSSL::Digest.base64digest('sha256', provider_public_key_raw)
  end

  def url(path)
    base = base_url
    base = base.chomp('/') if path.start_with?('/')
    "#{base}#{path}"
  end

  def update_info!(confirm: false)
    self.class.transaction do
      self.confirmed = true if confirm
      provider_info = Fasp::Request.new(self).get('/provider_info')
      assign_attributes(
        privacy_policy: provider_info['privacyPolicy'],
        sign_in_url: provider_info['signInUrl'],
        contact_email: provider_info['contactEmail'],
        fediverse_account: provider_info['fediverseAccount']
      )
      capabilities_info = provider_info['capabilities'] || []
      names = capabilities_info.map { |c| c['id'] }
      fasp_capabilities.where_not(name: names).destroy_all
      capabilities_info.each do |capability_info|
        fasp_capabilities.find_or_create_by!(name: capability_info['id'], version: capability_info['version'])
      end
      save!
    end
  end

  def delivery_failure_tracker
    @delivery_failure_tracker ||= DeliveryFailureTracker.new(base_url, resolution: :minutes)
  end

  def available?
    delivery_failure_tracker.available? || retry_worthwile?
  end

  def update_availability!
    new_value = Time.current unless delivery_failure_tracker.available?
    self.delivery_last_failed_at = new_value
    save!
  end

  def fasp_backfill_requests
    Fasp::BackfillRequest.where(fasp_provider_id: id)
  end

  def fasp_subscriptions
    Fasp::Subscription.where(fasp_provider_id: id)
  end

  def saved_changes?
    @saved_changes.present?
  end

  def saved_changes
    @saved_changes || {}
  end

  def save(validate: true)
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
    save! && self
  end

  def destroy
    if persisted?
      Fasp::Capability.write { |db| FaspCapabilityQueries::DeleteForProvider.call(db, fasp_provider_id: id) }
      Fasp::Subscription.delete_for_provider(id)
      Fasp::BackfillRequest.delete_for_provider(id)
      Fasp::DebugCallback.delete_for_provider(id)
      self.class.write { |db| FaspProviderQueries::Delete.call(db, id: id) }
    end
    mark_destroyed
    self
  end

  def destroy!
    destroy
  end

  def reload
    row = self.class.read { |db| FaspProviderQueries::Find.call(db, id: id) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find Fasp::Provider with 'id'=#{id.inspect}" unless row

    assign_row(row)
    remember_original!
    mark_persisted
    @fasp_capabilities = nil
    self
  end

  private

  def remember_original!
    @original = attribute_snapshot
    @saved_changes = {}
  end

  def attribute_snapshot
    {
      base_url: base_url, confirmed: confirmed?, contact_email: contact_email,
      delivery_last_failed_at: delivery_last_failed_at,
      fediverse_account: fediverse_account, name: name,
      privacy_policy: privacy_policy, provider_public_key_pem: provider_public_key_pem,
      remote_identifier: remote_identifier, server_private_key_pem: server_private_key_pem,
      sign_in_url: sign_in_url
    }
  end

  def assign_row(row)
    self.id = row.id
    self.base_url = row.base_url
    self.confirmed = row.confirmed
    self.contact_email = row.contact_email
    self.delivery_last_failed_at = row.delivery_last_failed_at
    self.fediverse_account = row.fediverse_account
    self.name = row.name
    self.privacy_policy = row.privacy_policy
    self.provider_public_key_pem = row.provider_public_key_pem
    self.remote_identifier = row.remote_identifier
    self.server_private_key_pem = row.server_private_key_pem
    self.sign_in_url = row.sign_in_url
    self.created_at = row.created_at
    self.updated_at = row.updated_at
  end

  def json_value(value)
    value.nil? || value.is_a?(String) ? JSON.generate(value) : JSON.generate(value)
  end

  def insert_record
    now = Time.current.floor(6)
    self.created_at ||= now
    self.updated_at = now
    self.server_private_key_pem ||= OpenSSL::PKey.generate_key('ed25519').private_to_pem
    row = self.class.write do |db|
      FaspProviderQueries::Insert.call(
        db,
        base_url: base_url, confirmed: confirmed?, contact_email: contact_email,
        delivery_last_failed_at: delivery_last_failed_at,
        fediverse_account: fediverse_account, name: name,
        privacy_policy: json_value(privacy_policy),
        provider_public_key_pem: provider_public_key_pem,
        remote_identifier: remote_identifier,
        server_private_key_pem: server_private_key_pem,
        sign_in_url: sign_in_url, created_at: created_at, updated_at: updated_at
      )
    end
    assign_row(row)
    mark_persisted
    save_assigned_capabilities!
    remember_original!
    self
  end

  def update_record
    now = Time.current.floor(6)
    current = attribute_snapshot
    changes = current.keys.each_with_object({}) do |key, hash|
      old = @original&.fetch(key, nil)
      hash[key] = [old, current[key]] if old != current[key]
    end
    self.updated_at = now
    row = self.class.write do |db|
      FaspProviderQueries::Update.call(
        db,
        id: id, base_url: base_url, confirmed: confirmed?, contact_email: contact_email,
        delivery_last_failed_at: delivery_last_failed_at,
        fediverse_account: fediverse_account, name: name,
        privacy_policy: json_value(privacy_policy),
        provider_public_key_pem: provider_public_key_pem,
        remote_identifier: remote_identifier,
        server_private_key_pem: server_private_key_pem,
        sign_in_url: sign_in_url, updated_at: updated_at
      )
    end
    assign_row(row) if row
    @saved_changes = changes
    remember_original!
    @saved_changes = changes
    self
  end

  def save_assigned_capabilities!
    return unless defined?(@fasp_capabilities) && @fasp_capabilities

    saved = @fasp_capabilities.map do |capability|
      capability.fasp_provider = self
      capability.fasp_provider_id = id
      capability.save! if capability.new_record?
      capability
    end
    @fasp_capabilities = nil
    saved
  end

  def retry_worthwile?
    delivery_last_failed_at && delivery_last_failed_at < RETRY_INTERVAL.ago
  end
end
