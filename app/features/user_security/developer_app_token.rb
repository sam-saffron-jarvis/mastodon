# frozen_string_literal: true

module UserSecurity::DeveloperAppToken
  def self.display_value(application, owner_id:)
    return unless owned_by?(application, owner_id)

    stored = Doorkeeper::AccessToken.read do |db|
      Queries::FirstToken.call(db, application_id: application.id, owner_id:)
    end
    stored || issue!(application, owner_id).token
  end

  def self.fetch_or_create(application, owner_id:)
    return unless owned_by?(application, owner_id)

    Doorkeeper::AccessToken.for_owner(application_id: application.id, resource_owner_id: owner_id) || issue!(application, owner_id)
  end

  # The next details page issues the replacement. Keep the existing
  # create-and-destroy path when the details page has not been opened yet.
  def self.rotate(application, owner_id:)
    fetch_or_create(application, owner_id:)&.destroy
  end

  def self.owned_by?(application, owner_id)
    application && application.owner_type == 'User' && application.owner_id == owner_id
  end
  private_class_method :owned_by?

  def self.issue!(application, owner_id)
    Doorkeeper::AccessToken.create!(
      application_id: application.id,
      resource_owner_id: owner_id,
      scopes: application.scopes,
      expires_in: Doorkeeper.configuration.access_token_expires_in,
      use_refresh_token: Doorkeeper.configuration.refresh_token_enabled?
    )
  end
  private_class_method :issue!
end
