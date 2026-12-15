# frozen_string_literal: true

# == Schema Information
#
# Table name: fasp_capabilities
#
#  id               :bigint(8)        not null, primary key
#  enabled          :boolean          default(FALSE), not null
#  name             :string           not null
#  version          :string           not null
#  created_at       :datetime         not null
#  updated_at       :datetime         not null
#  fasp_provider_id :bigint(8)        not null
#
class Fasp::Capability
  include StatusGraph::Record

  I = ActiveModel::Type::Integer.new(limit: 8)
  S = ActiveModel::Type::String.new
  B = ActiveModel::Type::Boolean.new
  T = StatusGraph::Record::TimeType.new

  attribute :id, I
  attribute :enabled, B, default: false
  attribute :name, S
  attribute :version, S
  attribute :created_at, T
  attribute :updated_at, T
  attribute :fasp_provider_id, I

  validates :name, presence: true
  validates :version, presence: true

  class << self
    def instantiate(attributes = {})
      record = new(attributes || {})
      record.send(:mark_persisted)
      record.send(:remember_original!)
      record
    end

    def from_row(row)
      instantiate(
        id: row.id, enabled: row.enabled, name: row.name, version: row.version,
        created_at: row.created_at, updated_at: row.updated_at,
        fasp_provider_id: row.fasp_provider_id
      )
    end

    def for_provider(provider_id)
      return [] unless provider_id

      read { |db| FaspCapabilityQueries::ForProvider.call(db, fasp_provider_id: provider_id) }.map { |row| from_row(row) }
    end

    def enabled_for?(provider_id, name)
      read { |db| FaspCapabilityQueries::Enabled.call(db, fasp_provider_id: provider_id, name:) }
    end

    def sync!(provider_id, advertised)
      names = advertised.map { |entry| entry['id'].to_s }
      write { |db| FaspCapabilityQueries::DeleteForProviderExceptNames.call(db, fasp_provider_id: provider_id, names:) }
      return if advertised.empty?

      existing = for_provider(provider_id).to_set { |capability| [capability.name, capability.version] }
      advertised.each do |entry|
        name = entry['id']
        version = entry['version']
        next unless existing.add?([name.to_s, version.to_s])

        new(fasp_provider_id: provider_id, name:, version:).save!
      end
    end

    def find_one(id)
      cast = cast_id(id)
      row = (read { |db| FaspCapabilityQueries::Find.call(db, id: cast) } if cast)
      return from_row(row) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Fasp::Capability with 'id'=#{id.inspect}"
    end
  end

  def fasp_provider
    return @fasp_provider if defined?(@fasp_provider) && @fasp_provider
    return nil if fasp_provider_id.nil?

    @fasp_provider = Fasp::Provider.find_by(id: fasp_provider_id)
  end

  def fasp_provider=(value)
    @fasp_provider = value
    self.fasp_provider_id = value&.id
  end

  def enabled? = !!enabled

  def major_version
    version.to_s.split('.').first
  end

  def save(validate: true)
    @fasp_provider.save! if @fasp_provider&.new_record?
    self.fasp_provider_id ||= @fasp_provider&.id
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
    true
  end

  def destroy
    if persisted?
      self.class.write { |db| FaspCapabilityQueries::Delete.call(db, id: id) }
    end
    mark_destroyed
    self
  end

  def destroy!
    destroy
  end

  def reload
    row = self.class.read { |db| FaspCapabilityQueries::Find.call(db, id: id) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find Fasp::Capability with 'id'=#{id.inspect}" unless row

    assign_row(row)
    remember_original!
    mark_persisted
    self
  end

  private

  def remember_original!
    @original_enabled = enabled?
    @original = attribute_snapshot
  end

  def attribute_snapshot
    [enabled?, name, version, fasp_provider_id]
  end

  def assign_row(row)
    self.id = row.id
    self.enabled = row.enabled
    self.name = row.name
    self.version = row.version
    self.created_at = row.created_at
    self.updated_at = row.updated_at
    self.fasp_provider_id = row.fasp_provider_id
  end

  def insert_record
    now = Time.current.floor(6)
    self.created_at ||= now
    self.updated_at = now
    row = self.class.write do |db|
      FaspCapabilityQueries::Insert.call(
        db, enabled: enabled?, name: name, version: version,
            created_at: created_at, updated_at: updated_at,
            fasp_provider_id: fasp_provider_id
      )
    end
    assign_row(row)
    remember_original!
    mark_persisted
    self
  end

  def update_record
    return self if attribute_snapshot == @original

    was_enabled = @original_enabled
    self.updated_at = Time.current.floor(6)
    row = self.class.write do |db|
      FaspCapabilityQueries::Update.call(
        db, id: id, enabled: enabled?, name: name, version: version,
            fasp_provider_id: fasp_provider_id, updated_at: updated_at
      )
    end
    assign_row(row) if row
    remember_original!
    update_remote_capability(was_enabled) if was_enabled != enabled?
    self
  end

  def update_remote_capability(was_enabled)
    return if was_enabled == enabled?
    return unless fasp_provider

    path = "/capabilities/#{name}/#{major_version}/activation"
    if enabled?
      Fasp::Request.new(fasp_provider).post(path)
    else
      Fasp::Request.new(fasp_provider).delete(path)
    end
  end
end
