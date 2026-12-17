# frozen_string_literal: true

# A public profile, not the viewer. Never use page rows as the source of
# authentication, quote visibility, or authorization to mutate an account.
class TimelineAuthor < NativeTimeline::Profile
  Owner = Data.define(:role_id, :role, :settings) do
    def email_subscriptions_enabled? = settings['email_subscriptions']
  end

  def self.model_name = Account.model_name

  def self.load(db, ids)
    NativeTimelineAccountQueries::PageAuthors.call(db, ids:).transform_values! { |row| new(row) }
  end

  alias read_attribute_for_serialization public_send
  alias group group?
  alias bot bot?

  def user
    return if user_id.nil?

    @user ||= begin
      role = UserRole.instantiate(@row.assigned_role) if @row.assigned_role
      Owner.new(role_id, role, UserSettingsSerializer.load(@row.user_settings))
    end
  end

  def user_prefers_noindex? = user&.settings&.[]('noindex')
  def user_shows_application? = user&.settings&.[]('show_application')
  def user_email_subscriptions_enabled? = user&.email_subscriptions_enabled?
  def user_can?(permission) = user&.role&.can?(permission)

  def fields
    @fields ||= AccountProfiles::Fields.read(self, fields: @row.fields)
  end

  def emojis(source: nil)
    @emojis ||= CustomEmoji.from_text([note, display_name, fields.map(&:name), fields.map(&:value)].join(' '), domain, source:)
  end

  def avatar_urls = @avatar_urls ||= NativeTimeline::Assets.profile_urls(self, :avatar)
  def header_urls = @header_urls ||= NativeTimeline::Assets.profile_urls(self, :header)
  def moved_to_account
    return @destination if defined?(@destination)

    @destination = Account.find_by(id: moved_to_account_id) if moved?
  end

  # Viewer-side lookups must honor the relations installed by the first
  # visible quote. Reverse follows use the author's ID, never the viewer map.
  def followed_by?(viewer, source: nil) = viewer.following?(id, source:)

  def following?(viewer, source: nil)
    return Relationships::Reads.following?(id, viewer.id) unless source

    source.following?(id, viewer) { Relationships::Reads.following?(id, viewer.id) }
  end

  def ==(other) = other.is_a?(TimelineAuthor) && id == other.id
  alias eql? ==
  def hash = id.hash
end
