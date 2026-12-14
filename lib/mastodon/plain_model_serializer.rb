# frozen_string_literal: true

module Mastodon
  # ActiveJob arguments cannot carry plain model instances directly. The
  # retired ActiveRecord models used GlobalID; serialize known plain models as
  # an explicit class-name/id reference and resolve them with the public finder.
  class PlainModelSerializer < ActiveJob::Serializers::ObjectSerializer
    CLASS_NAMES = %w(
      Account
      User
      UserRole
      Status
      StatusStat
      Mention
      Poll
      Quote
      Tag
      TaggedObject
      MediaAttachment
      PreviewCard
      PreviewCardProvider
      Collection
      CollectionItem
      Notification
      NotificationRequest
      Report
      ReportNote
      Appeal
      AccountWarning
      AccountModerationNote
      AccountDeletionRequest
      AccountDomainBlock
      AccountNote
      AccountPin
      AccountMigration
      AccountSummary
      AccountRelationshipSeveranceEvent
      Backup
      BulkImport
      BulkImportRow
      EmailSubscription
      TermsOfService
      Announcement
      WebauthnCredential
      DomainBlock
      UnavailableDomain
      ModerationSubscription
      ModerationSubscriptionAdvisory
      ModerationSuggestion
      Fasp::Provider
      Fasp::Capability
      Admin::ActionLog
    ).freeze

    def klass
      NilClass
    end

    def serialize?(argument)
      return false if defined?(ActiveRecord::Base) && argument.is_a?(ActiveRecord::Base)

      CLASS_NAMES.include?(argument.class.name) &&
        argument.respond_to?(:id) &&
        !argument.id.nil? &&
        argument.class.respond_to?(:find)
    end

    def serialize(record)
      super(
        'class_name' => record.class.name,
        'id' => record.id
      )
    end

    def deserialize(hash)
      class_name = hash['class_name']
      raise ArgumentError, "Unsupported plain model #{class_name.inspect}" unless CLASS_NAMES.include?(class_name)

      klass = class_name.safe_constantize
      raise ArgumentError, "Unknown plain model #{class_name.inspect}" unless klass&.respond_to?(:find)

      klass.find(hash['id'])
    end
  end
end
