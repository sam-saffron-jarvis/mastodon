# frozen_string_literal: true

require_relative 'boot'

require 'rails'

require_relative '../lib/mastodon/qsql_runtime'

unless Mastodon::QsqlRuntime.ar_free?
  require 'active_record/railtie'
end
# require 'active_storage/engine'
require 'action_controller/railtie'
require 'action_view/railtie'
require 'action_mailer/railtie'
require 'active_job/railtie'
# require 'action_cable/engine'
# require 'action_mailbox/engine'
# require 'action_text/engine'
# require 'rails/test_unit/railtie'

# Used to be implicitly required in action_mailbox/engine
require 'mail'

# Require the gems listed in Gemfile, including any gems
# you've limited to :test, :development, or :production.
Bundler.require(*Rails.groups)
Mastodon::QsqlRuntime.install_ar_free_qsql_compat!
# discard requires active_record eagerly; keep normal Rails behavior available,
# but do not load the Active Record library in the AR-free runtime.
require 'discard' unless Mastodon::QsqlRuntime.ar_free?

# Migration safety tooling is required only when Rails' ActiveRecord railtie is
# part of the runtime; QSQL_AR_FREE=1 production boots without it.
require 'strong_migrations' unless Mastodon::QsqlRuntime.ar_free?

require_relative '../lib/exceptions'
require_relative '../lib/mastodon/plain_model_serializer'
require_relative '../lib/sanitize_ext/sanitize_config'
require_relative '../lib/paperclip/url_generator_extensions'
require_relative '../lib/paperclip/attachment_extensions'

require_relative '../lib/paperclip/gif_transcoder'
require_relative '../lib/paperclip/transcoder'
require_relative '../lib/paperclip/type_corrector'
require_relative '../lib/paperclip/response_with_limit_adapter'
require_relative '../lib/terrapin/multi_pipe_extensions'
require_relative '../lib/mastodon/middleware/public_file_server'
require_relative '../lib/mastodon/middleware/socket_cleanup'
require_relative '../lib/mastodon_request_throttle'
require_relative '../lib/mastodon/email_configuration_helper'
require_relative '../lib/mastodon/feature'
require_relative '../lib/mastodon/snowflake'
require_relative '../lib/mastodon/version'
require_relative '../lib/devise/strategies/two_factor_ldap_authenticatable'
require_relative '../lib/devise/strategies/two_factor_pam_authenticatable'
require_relative '../lib/elasticsearch/client_extensions'
require_relative '../lib/chewy/settings_extensions'
require_relative '../lib/chewy/index_extensions'
require_relative '../lib/chewy/strategy/mastodon'
require_relative '../lib/chewy/strategy/bypass_with_warning'
require_relative '../lib/rails/engine_extensions'
require_relative '../lib/action_dispatch/remote_ip_extensions'
unless Mastodon::QsqlRuntime.ar_free?
  require_relative '../lib/active_record/database_tasks_extensions'
  require_relative '../lib/active_record/batches'
end
require_relative '../lib/simple_navigation/item_extensions'
require_relative '../lib/json-canonicalization/floats_fix'
require_relative '../lib/json-ld/safe_rdf'

Bundler.require(:pam_authentication) if ENV['PAM_ENABLED'] == 'true'

module Mastodon
  class Application < Rails::Application
    # Initialize configuration defaults for originally generated Rails version.
    config.load_defaults 8.1

    # A feature may keep its SQL beside its commands. Both directories must be
    # loaded before qsql checks write grants, even without Rails eager loading.
    config.qsql.query_globs = %w(app/queries/**/*.rb app/features/**/queries.rb)

    if Mastodon::QsqlRuntime.ar_free?
      # Qsql.with uses our standalone Qsql::Pool source (config/initializers/qsql_runtime.rb).
      config.qsql.pools = :direct
      config.qsql.direct_pool_size = nil
      config.qsql.preload_model_metadata = [].freeze
    else
      config.qsql.direct_pool_size = 2
    end
    config.x.qsql_direct_write_grants = {
      token_tracking: %w(NativeApiAuthQueries::TrackLastUse).freeze,
      everyone_role: %w(NativeApiAuthQueries::InsertEveryone).freeze,
      account_aliases: %w(
        AccountAliases::Queries::Insert AccountAliases::Queries::Delete AccountAliases::Queries::PurgeBatch
      ).freeze,
      tag_follows: %w(
        TagFollows::Queries::Insert TagFollows::Queries::ByAccountAndTag[lock]
        TagFollows::Queries::DeleteById TagFollows::Queries::DeleteAccountBatch TagFollows::Queries::ReassignById
      ).freeze,
      list_write: %w(
        ListQueries::InsertList
        ListQueries::UpdateList[title]
        ListQueries::UpdateList[replies_policy]
        ListQueries::UpdateList[exclusive]
        ListQueries::UpdateList[replies_policy,title]
        ListQueries::UpdateList[exclusive,title]
        ListQueries::UpdateList[exclusive,replies_policy]
        ListQueries::UpdateList[exclusive,replies_policy,title]
        ListQueries::LockOwnedId
        ListQueries::DeleteList
        ListQueries::InsertMembership
        ListQueries::DeleteMembershipById
        ListQueries::DeleteMembershipsForList
        ListQueries::DeleteMembershipsForListAccounts
        ListQueries::DeleteMembershipsForOwnedLists
        ListQueries::PurgeMembershipBatch
        ListQueries::PurgeOwnedBatch
        ListQueries::ReassignMembershipsForFollows
      ).freeze,
      marker_write: %w(NativeMarkerQueries::Insert NativeMarkerQueries::LockedOwned NativeMarkerQueries::Update).freeze,
      scheduled_status_lifecycle: %w(
        NativeScheduledStatusQueries::Insert
        NativeScheduledStatusQueries::Update NativeScheduledStatusQueries::NullifyMedia
        NativeScheduledStatusQueries::Delete NativeScheduledStatusQueries::DeleteBatch
      ).freeze,
      appeal_write: %w(
        AppealQueries::Insert
        AppealQueries::Approve
        AppealQueries::Reject
        AppealQueries::Delete
      ).freeze,
      terms_of_service_write: %w(
        InstanceTerms::Queries::Insert
        InstanceTerms::Queries::UpdateDraft
        InstanceTerms::Queries::ClaimDistribution
        InstanceTerms::Queries::SetEffectiveDate
        InstanceTerms::Queries::RequireInterstitial
        InstanceTerms::Queries::Delete
      ).freeze,
      warning_preset_write: %w(
        AccountWarningPresetQueries::Insert
        AccountWarningPresetQueries::InsertWithId
        AccountWarningPresetQueries::Update[action_category]
        AccountWarningPresetQueries::Update[action_category,text]
        AccountWarningPresetQueries::Update[action_category,text,title]
        AccountWarningPresetQueries::Update[action_category,title]
        AccountWarningPresetQueries::Update[text]
        AccountWarningPresetQueries::Update[text,title]
        AccountWarningPresetQueries::Update[title]
        AccountWarningPresetQueries::Delete
      ).freeze,
      custom_emoji_category_write: %w(
        CustomEmojiCategoryQueries::Insert
        CustomEmojiCategoryQueries::InsertWithId
        CustomEmojiCategoryQueries::LockByName
        CustomEmojiCategoryQueries::Update[featured_emoji_id]
        CustomEmojiCategoryQueries::Update[featured_emoji_id,name]
        CustomEmojiCategoryQueries::Update[name]
        CustomEmojiCategoryQueries::Delete
      ).freeze,
      cache_recount: %w(
        CounterRecount::Queries::RecountAccounts
        CounterRecount::Queries::RecountStatuses
      ).freeze,
      account_merge: %w(
        AccountMerge::Queries::LockAccounts AccountMerge::Queries::Collections
        AccountMerge::Queries::CollectionMemberships AccountMerge::Queries::DeletionRequests
        AccountMerge::Queries::ListMemberships
        AccountMerge::Queries::BlockedEmailReferences
        AccountMerge::Queries::WarningSubjects
        AccountMerge::Queries::AppealAuthors
        AccountMerge::Queries::ModerationNoteSubjects
        AccountMerge::Queries::ModerationNoteAuthors
      ).freeze,
      filter_write: %w(
        FilterQueries::Category[lock] FilterQueries::LockKeywordCategory
        FilterQueries::InsertCategory FilterQueries::UpdateCategory FilterQueries::DeleteCategory
        FilterQueries::DeleteCategoryKeywords FilterQueries::DeleteCategoryStatusRules
        FilterQueries::InsertKeyword FilterQueries::UpdateKeyword FilterQueries::DeleteKeyword
        FilterQueries::UpdateKeywordFromSnapshot FilterQueries::UpdateKeywordFromSnapshot[legacy_guard]
        FilterQueries::UpdateLegacyCategoryFromSnapshot FilterQueries::DeleteOwnedKeyword
        FilterQueries::InsertStatusRule FilterQueries::DeleteOwnedStatusRule
        FilterQueries::PurgeCategories
      ).freeze,
      announcement_write: %w(
        Announcements::Queries::Insert
        Announcements::Queries::Edit
        Announcements::Queries::Publish Announcements::Queries::Unpublish
        Announcements::Queries::PrepareBroadcast
        Announcements::Queries::Expire
        Announcements::Queries::ClaimDistribution
        Announcements::Queries::Delete
        AnnouncementMuteQueries::Insert AnnouncementMuteQueries::LockedFindId
        AnnouncementMuteQueries::DeleteForAnnouncement AnnouncementMuteQueries::DeleteForAccount
        AnnouncementReactionQueries::Insert AnnouncementReactionQueries::Delete
      ).freeze,
      site_upload_write: %w(
        SiteUploadQueries::Insert
        SiteUploadQueries::Update
        SiteUploadQueries::Delete
      ).freeze,
      moderation_suggestion_write: %w(
        ModerationSuggestionQueries::Insert
        ModerationSuggestionQueries::Update
        ModerationSuggestionQueries::Upsert
        ModerationSuggestionQueries::Delete
        ModerationSuggestionQueries::DeleteByIds
        ModerationSuggestionQueries::UpdateStateByIds
        ModerationSuggestionQueries::UpdateSubscriptionByIds
      ).freeze,
      account_migration_write: %w(
        AccountMigrationQueries::Insert
        AccountMigrationQueries::Update
        AccountMigrationQueries::Delete
        AccountMigrationQueries::DeleteByAccountId
      ).freeze,
      account_summary_write: %w(
        AccountSummaryQueries::Upsert
        AccountSummaryQueries::Delete
        AccountSummaryQueries::RefreshDelete
        AccountSummaryQueries::RefreshUpsert
      ).freeze,
      account_domain_block_write: %w(
        AccountDomainBlockQueries::Insert
        AccountDomainBlockQueries::Update
        AccountDomainBlockQueries::Delete
        AccountDomainBlockQueries::DeleteByAccountId
      ).freeze,
      account_note_write: %w(
        AccountNoteQueries::Insert
        AccountNoteQueries::ReassignOwner AccountNoteQueries::ReassignTarget
        AccountNoteQueries::Update
        AccountNoteQueries::Delete
        AccountNoteQueries::DeleteByIds
      ).freeze,
      account_pin_write: %w(
        AccountPinQueries::Insert
        AccountPinQueries::ReassignOwner AccountPinQueries::ReassignTarget
        AccountPinQueries::Delete
        AccountPinQueries::DeleteByIds
      ).freeze,
      account_deletion_request_write: %w(
        AccountDeletionRequestQueries::Insert
        AccountDeletionRequestQueries::Delete
        AccountDeletionRequestQueries::DeleteByAccountId
        AccountDeletionRequestQueries::DeleteAll
      ).freeze,
      report_write: %w(
        ReportQueries::RemoveStatusEvidence
        ReportQueries::AppendStatusEvidence
        ReportQueries::Insert
        ReportQueries::SetAssignment ReportQueries::SetResolution ReportQueries::SetReason
        ReportQueries::Update
        ReportQueries::Delete
        ReportQueries::Touch
      ).freeze,
      report_note_write: %w(
        ReportNoteQueries::Insert
        ReportNoteQueries::Update
        ReportNoteQueries::Delete
        ReportNoteQueries::DeleteByReportId
      ).freeze,
      server_check_write: %w(
        Admin::ServerCheckQueries::Insert
        Admin::ServerCheckQueries::Update
        Admin::ServerCheckQueries::Delete
        Admin::ServerCheckQueries::DeleteAll
      ).freeze,
      email_subscription_write: %w(
        EmailSubscriptionQueries::Insert
        EmailSubscriptionQueries::Confirm
        EmailSubscriptionQueries::Delete
        EmailSubscriptionQueries::DeleteByIds
        EmailSubscriptionQueries::DeleteAll
      ).freeze,
      action_log_write: %w(
        Admin::ActionLogQueries::Insert
        Admin::ActionLogQueries::Delete
        Admin::ActionLogQueries::DeleteByAccountId
      ).freeze,
      collection_report_write: %w(
        CollectionReportQueries::Insert
        CollectionReportQueries::Delete
        CollectionReportQueries::DeleteByReportId
        CollectionReportQueries::DeleteByCollectionId
      ).freeze,
      email_domain_block_write: %w(
        EmailDomainBlockQueries::Insert
        EmailDomainBlockQueries::Update
        EmailDomainBlockQueries::Delete
      ).freeze,
      ip_block_write: %w(
        IpBlockQueries::Insert
        IpBlockQueries::Update
        IpBlockQueries::Delete
        IpBlockQueries::DeleteByIds
      ).freeze,
      rule_write: %w(
        RuleQueries::Insert
        RuleQueries::Update
        RuleQueries::Delete
        RuleTranslationQueries::Insert
        RuleTranslationQueries::Update
        RuleTranslationQueries::Delete
        RuleTranslationQueries::DeleteByRuleId
      ).freeze,
      software_write: %w(
        SoftwareUpdateQueries::Insert
        SoftwareUpdateQueries::Upsert
        SoftwareUpdateQueries::Delete
        SoftwareUpdateQueries::DeleteByVersionsNot
        SoftwareDeprecationQueries::Insert
        SoftwareDeprecationQueries::UpdateAll
        SoftwareDeprecationQueries::Delete
        SoftwareDeprecationQueries::DeleteByBranchNot
      ).freeze,
      block_write: %w(
        UsernameBlockQueries::Insert
        UsernameBlockQueries::Update
        UsernameBlockQueries::Delete
        CanonicalEmailBlocks::Queries::Insert
        CanonicalEmailBlocks::Queries::Delete
        CanonicalEmailBlocks::Queries::DeleteByReferenceAccountId
        CanonicalEmailBlocks::Queries::DeleteByHash
      ).freeze,
      annual_report_write: %w(
        GeneratedAnnualReportQueries::Insert
        GeneratedAnnualReportQueries::MarkViewed
        GeneratedAnnualReportQueries::DeleteForAccount
      ).freeze,
      settings_write: %w(
        SettingQueries::Insert
        SettingQueries::Update
        SettingQueries::UpdateByVar
        SettingQueries::DeleteByVar
        Web::SettingQueries::Insert
        Web::SettingQueries::Update
        Web::SettingQueries::DeleteByUser
      ).freeze,
      trend_write: %w(
        PreviewCardProviderQueries::ReviewMany PreviewCardProviderQueries::ReviewOne
        RankedTrendQueries::UpsertStatuses RankedTrendQueries::UpsertTags RankedTrendQueries::UpsertLinks
        RankedTrendQueries::DeleteStatuses RankedTrendQueries::DeleteTags RankedTrendQueries::DeleteLinks
        RankedTrendQueries::RecalculateStatusRanks RankedTrendQueries::RecalculateTagRanks RankedTrendQueries::RecalculateLinkRanks
        RankedTrendQueries::RequestProviderReview RankedTrendQueries::RequestTagReview RankedTrendQueries::SetStatusTrendable RankedTrendQueries::ReviewTags
        RankedTrendQueries::SetLinkTrendable RankedTrendQueries::UpdateTagPeak RankedTrendQueries::UpdateLinkPeak
      ).freeze,
      status_graph_write: %w(
        StatusGraphQueries::InsertStatus StatusGraphQueries::InsertStatusWithId
        StatusGraphQueries::InsertStatusWithId[ignore_id_collision]
        StatusGraphQueries::UpdateStatus StatusGraphQueries::DeleteStatus
        StatusGraphQueries::PatchStatusesByIds
        StatusGraphQueries::DiscardStatus[updated_at] StatusGraphQueries::DiscardReblogs
        Reblogs::Queries::LockKeptTarget StatusGraphQueries::LockStatus
        StatusGraphQueries::UpdateStatusUri StatusGraphQueries::UpdateStatusPollId
        StatusGraphQueries::UpdateStatusConversation
        StatusGraphQueries::EnsureDiscardedStatusStat
        StatusGraphQueries::InsertStatusStat StatusGraphQueries::UpdateStatusStat StatusGraphQueries::DeleteStatusStat
        StatusGraphQueries::SetRemoteStatusCounts
        StatusGraphQueries::DecrementAccountStatusCount
        StatusGraphQueries::IncrementStatusStatCount StatusGraphQueries::DecrementStatusStatCount
        StatusGraphQueries::InsertConversation StatusGraphQueries::UpdateConversation StatusGraphQueries::DeleteConversation
        StatusGraphQueries::InsertConversationForUri StatusGraphQueries::SetConversationRoot
        Quotes::Queries::InsertQuote Quotes::Queries::UpdateQuote Quotes::Queries::DeleteQuote
        Quotes::Queries::TouchQuote Quotes::Queries::TransferAuthor Quotes::Queries::TransferTarget
        StatusGraphQueries::InsertPoll StatusGraphQueries::UpdatePoll StatusGraphQueries::DeletePoll
        PollVoteQueries::Insert PollVoteQueries::DeleteForPoll PollVoteQueries::Reassign
        StatusGraphQueries::InsertMention StatusGraphQueries::UpdateMention StatusGraphQueries::DeleteMention
        StatusGraphQueries::InsertTag StatusGraphQueries::UpdateTag StatusGraphQueries::DeleteTag
        TagQueries::RecordStatusUsage
        StatusGraphQueries::InsertTaggedObject StatusGraphQueries::UpdateTaggedObject StatusGraphQueries::DeleteTaggedObject
        StatusGraphQueries::InsertPreviewCardsStatus StatusGraphQueries::DeletePreviewCardsStatus
        StatusGraphQueries::InsertPreviewCard StatusGraphQueries::UpdatePreviewCard StatusGraphQueries::DeletePreviewCard
        PreviewCardQueries::ClearImages PreviewCardQueries::DeleteStatusLinks
        StatusGraphQueries::InsertStatusEdit StatusGraphQueries::DeleteStatusEdit
        ConversationMutes::Queries::Insert ConversationMutes::Queries::Delete ConversationMutes::Queries::PurgeBatch
        ConversationMutes::Queries::LockedOwned ConversationMutes::Queries::LockedOwnedNullConversation
        StatusPins::Queries::InsertStatusPin StatusPins::Queries::UpdateStatusPin StatusPins::Queries::DeleteStatusPin
        StatusPins::Queries::Transfer StatusPins::Queries::DeleteForAccount StatusPins::Queries::LockPinOwner
        ActivityPubReplyFilterQueries::TouchFetchedReplies ActivityPubReplyFilterQueries::ClaimRootReplyFetch
        PreviewCardAttributionQueries::UpdateAttribution
        StatusGraphQueries::InsertStatusTrend StatusGraphQueries::UpdateStatusTrend StatusGraphQueries::DeleteStatusTrend
        AccountLifecycle::Queries::DeleteStatusTrends
        StatusGraphQueries::InsertTagTrend StatusGraphQueries::UpdateTagTrend StatusGraphQueries::DeleteTagTrend
        StatusGraphQueries::InsertPreviewCardTrend StatusGraphQueries::UpdatePreviewCardTrend StatusGraphQueries::DeletePreviewCardTrend
        StatusGraphQueries::InsertPreviewCardProvider StatusGraphQueries::UpdatePreviewCardProvider StatusGraphQueries::DeletePreviewCardProvider
        StatusGraphQueries::InsertCustomEmoji StatusGraphQueries::UpdateCustomEmoji StatusGraphQueries::DeleteCustomEmoji
        AccountConversations::Queries::AccountConversationsContainingStatus
        AccountConversations::Queries::InsertAccountConversation AccountConversations::Queries::UpdateAccountConversation AccountConversations::Queries::DeleteAccountConversation
        FeaturedCollections::Queries::InsertCollection FeaturedCollections::Queries::UpdateCollection FeaturedCollections::Queries::DeleteCollection
        FeaturedCollections::Queries::InsertCollectionItem FeaturedCollections::Queries::UpdateCollectionItem FeaturedCollections::Queries::DeleteCollectionItem
        FeaturedCollections::Queries::IncrementCollectionItemCount FeaturedCollections::Queries::PruneMissing
        FeaturedCollections::Queries::ExpiredCollectionItems
        StatusGraphQueries::UpdateMediaAttachment StatusGraphQueries::DeleteMediaAttachment
        MediaAttachmentQueries::SetAccount MediaAttachmentQueries::SetStatus MediaAttachmentQueries::SetDescription
        MediaAttachmentQueries::SetMetadata MediaAttachmentQueries::SetProcessing MediaAttachmentQueries::SetUpdatedAt
        MediaAttachmentQueries::SetProcessingState MediaAttachmentQueries::CompleteProcessing
        MediaAttachmentQueries::Insert MediaAttachmentQueries::Insert[explicit_id]
        MediaAttachmentQueries::DeleteMany MediaAttachmentQueries::ClearShortcodes MediaAttachmentQueries::ClearCachedFiles
        StatusGraphQueries::AddStatusTag StatusGraphQueries::RemoveStatusTag StatusGraphQueries::DeleteStatusTags
        StatusGraphQueries::UnattachedMediaForAccount[lock]
        StatusGraphQueries::AccountMediaForUpdate[lock]
        StatusGraphQueries::AttachMediaAttachment[timestamp] StatusGraphQueries::AttachMediaAttachmentsByIds
        StatusGraphQueries::SilenceMentions StatusGraphQueries::DeleteTaggedObjectsByIds
        NativeFeaturedTagQueries::Insert NativeFeaturedTagQueries::InsertAll NativeFeaturedTagQueries::UpdateName
        NativeFeaturedTagQueries::Destroy NativeFeaturedTagQueries::IncrementFor
        NativeFeaturedTagQueries::DecrementCount NativeFeaturedTagQueries::DecrementCountAndClearLastStatus
        NativeFeaturedTagQueries::DecrementCountAndSetLastStatus
        NativeFeaturedTagQueries::DestroyForAccountAndTagNames NativeFeaturedTagQueries::DestroyForAccountExcludingTagNames
        NativeFeaturedTagQueries::DestroyForAccount
        Favourites::Queries::Insert Favourites::Queries::Lock Favourites::Queries::Delete
        Favourites::Queries::Purge Favourites::Queries::Reattribute Favourites::Queries::ChangeStat
        Bookmarks::Queries::Insert Bookmarks::Queries::LockedFind Bookmarks::Queries::Delete
        Bookmarks::Queries::DeleteWithLocalCleanupPolicy Bookmarks::Queries::Purge
      ).freeze,
      identity_write: %w(
        AccountQueries::Insert
        AccountQueries::InsertWithId
        AccountQueries::UpdateAll
        AccountQueries::Delete
        UserQueries::EraseInactiveSignupIps
        UserQueries::ConsumeOtp UserQueries::ConsumeOtpBackupCode
        UserQueries::LockForAccountSecurity
        UserQueries::Insert
        UserQueries::InsertWithId
        UserQueries::UpdateAll
        UserQueries::Delete
        UserQueries::DeleteMany
        UserQueries::LockExpiredRegistrations
        IdentityQueries::Insert
        IdentityQueries::InsertWithId
        IdentityQueries::UpdateAll
        IdentityQueries::LinkUnassigned
        IdentityQueries::Delete
        LoginActivityQueries::Insert
        LoginActivityQueries::InsertWithId
        LoginActivityQueries::Delete
        LoginActivityQueries::DeleteByUser
        LoginActivityQueries::DeleteByIds
        WebauthnCredentialQueries::AdvanceVerifiedSignCount
        WebauthnCredentialQueries::Insert
        WebauthnCredentialQueries::InsertWithId
        WebauthnCredentialQueries::Delete
        WebauthnCredentialQueries::DeleteByUser
        SessionActivationQueries::Insert
        SessionActivationQueries::RecordActivity SessionActivationQueries::LockForPushReplacement SessionActivationQueries::SetPushSubscription
        SessionActivationQueries::InsertWithId
        SessionActivationQueries::UpdateAll
        SessionActivationQueries::DestroySelected
        SessionActivationQueries::DestroyOwnedToken
        SessionActivationQueries::DestroyOwnedSubscription
        SessionActivationQueries::UpdateIpNullByIds
        InviteQueries::Insert
        InviteQueries::InsertWithId
        InviteQueries::UpdateAll
        InviteQueries::IncrementUses
        InviteQueries::Delete
        InviteQueries::DeleteUnused
        InviteQueries::Expire
        InviteQueries::ExpireAvailable
        AccountModerationNoteQueries::Insert
        AccountModerationNoteQueries::InsertWithId
        AccountModerationNoteQueries::UpdateAll
        AccountModerationNoteQueries::Delete
        AccountModerationNoteQueries::DeleteWhere
        AccountModerationNoteQueries::DeleteForTargetAccounts
        AccountWarningQueries::Overrule
        AccountWarningQueries::Insert
        AccountWarningQueries::InsertWithId
        AccountWarningQueries::UpdateAll
        AccountWarningQueries::Delete
        SeveredRelationshipQueries::ReassignRemoteAccount
        SeveredRelationshipQueries::ReassignLocalAccount
        SeveredRelationshipQueries::Insert
        SeveredRelationshipQueries::InsertWithId
        SeveredRelationshipQueries::UpdateAll
        SeveredRelationshipQueries::InsertAll
        SeveredRelationshipQueries::Delete
        RelationshipSeveranceEventQueries::MarkDomainPurged
        RelationshipSeveranceEventQueries::Insert
        RelationshipSeveranceEventQueries::InsertWithId
        RelationshipSeveranceEventQueries::UpdateAll
        RelationshipSeveranceEventQueries::Delete
        AccountRelationshipSeveranceEventQueries::Insert
        AccountRelationshipSeveranceEventQueries::InsertWithId
        AccountRelationshipSeveranceEventQueries::UpdateAll
        AccountRelationshipSeveranceEventQueries::Delete
        Relationships::Blocks::Queries::InsertPair
        Relationships::Blocks::Queries::UpdateFederationUri
        Relationships::Blocks::Queries::DeletePair
        Relationships::Blocks::Queries::Insert
        Relationships::Blocks::Queries::InsertWithId
        Relationships::Blocks::Queries::UpdateAll
        Relationships::Blocks::Queries::Delete
        Relationships::Follows::Queries::Insert
        Relationships::Follows::Queries::InsertWithId
        Relationships::Follows::Queries::UpdateAll
        Relationships::Follows::Queries::Delete
        Relationships::Follows::Queries::DeleteSelected
        Relationships::Follows::Queries::LockForRevocation
        FollowRequestQueries::ByPair[locked]
        FollowRequestQueries::LockForAuthorization
        FollowRequestQueries::Insert
        FollowRequestQueries::UpdateOptions
        FollowRequestQueries::Delete
        FollowRequestQueries::DeleteOutgoing
        FollowRequestQueries::TransferListMemberships
        FollowRequestQueries::ReassignOutgoing
        FollowRequestQueries::ReassignIncoming
        MuteQueries::Insert
        MuteQueries::ExpiredForUpdate
        MuteQueries::UpdateExpiry
        MuteQueries::UpdateNotifications
        MuteQueries::Delete
        MuteQueries::ReattributeAccount
        MuteQueries::ReattributeTarget
        MuteQueries::PurgeOwner
        MuteQueries::PurgeTarget
        UserRoleQueries::Insert
        UserRoleQueries::InsertWithId
        UserRoleQueries::UpdateAll
        UserRoleQueries::EnsureEveryone
        UserRoleQueries::Delete
      ).freeze,
      federation_write: %w(
        TombstoneQueries::Insert
        TombstoneQueries::Update
        TombstoneQueries::Delete
        TombstoneQueries::DeleteByAccount
        WebhookQueries::Insert
        WebhookQueries::Update
        WebhookQueries::Delete
        RelayQueries::Insert
        RelayQueries::Update
        RelayQueries::Delete
        RelayQueries::DeletePreferences
        RelayPreferenceQueries::Insert
        RelayPreferenceQueries::Update
        RelayPreferenceQueries::Delete
        RelayPreferenceQueries::Upsert
        RelayPreferenceQueries::UpsertAll
        UnavailableDomainQueries::Insert
        UnavailableDomainQueries::Update
        UnavailableDomainQueries::Delete
        DomainBlockQueries::Insert
        DomainBlockQueries::Update
        DomainBlockQueries::Delete
        DomainBlockQueries::SilenceAccounts
        DomainBlockQueries::SuspendAccounts
        DomainBlockQueries::UnsilenceAccounts
        DomainBlockQueries::UnsuspendAccounts
        NativeDomainAllowQueries::Insert
        NativeDomainAllowQueries::Delete
        AccountLifecycle::Queries::SuspendUnallowedDomainAccounts
        InstanceModerationNoteQueries::Insert
        InstanceModerationNoteQueries::Delete
        InstanceQueries::Refresh
        InstanceQueries::RefreshConcurrently
        PostUpgradeQueries::UpdateOstatusWebfinger
        NotificationDelivery::Queries::DeleteFilteredForSenders
        NotificationDelivery::Queries::UnfilterForSender
        NotificationDelivery::Queries::DeleteSimilar
        NotificationDelivery::Queries::DeleteSimilar[typed]
        NotificationDelivery::Queries::DeleteSimilar[untyped]
        NotificationPermissionQueries::Insert
        NotificationPermissionQueries::Update
        NotificationPermissionQueries::DeleteById
        NotificationPermissionQueries::Delete
        NotificationPermissionQueries::Delete[account]
        NotificationPermissionQueries::Delete[from_account]
        NotificationPermissionQueries::Delete[from_accounts]
        NotificationPermissionQueries::Delete[account,from_account]
        NotificationPermissionQueries::Delete[account,from_accounts]
        NotificationPolicies::Queries::Insert
        NotificationPolicies::Queries::Update
        NotificationPolicies::Queries::Delete
        FaspFollowRecommendationQueries::Insert
        FaspFollowRecommendationQueries::Delete
        FaspFollowRecommendationQueries::DeleteOutdated
        FaspDebugCallbackQueries::Insert
        FaspDebugCallbackQueries::Delete
        FaspDebugCallbackQueries::DeleteForProvider
        FaspBackfillRequestQueries::Insert
        FaspBackfillRequestQueries::Update
        FaspBackfillRequestQueries::DeleteForProvider
        FaspSubscriptionQueries::Insert
        FaspSubscriptionQueries::Delete
        FaspSubscriptionQueries::DeleteForProvider
      ).freeze,
      notification_write: %w(
        NotificationQueries::Insert
        NotificationQueries::Update
        NotificationQueries::Delete
        NotificationQueries::DeleteWhere
        NotificationQueries::DeleteWhere[account_id]
        NotificationQueries::DeleteWhere[from_account_id]
        NotificationQueries::DeleteWhere[from_account_ids]
        NotificationQueries::DeleteWhere[id]
        NotificationQueries::DeleteWhere[ids]
        NotificationRequestQueries::Insert
        NotificationRequestQueries::Update
        NotificationRequestQueries::Delete
        NotificationRequestQueries::DeleteWhere
        NotificationRequestQueries::DeleteWhere[account_id]
        NotificationRequestQueries::DeleteWhere[from_account_id]
        NotificationRequestQueries::DeleteWhere[from_account_ids]
        NotificationRequestQueries::DeleteWhere[id]
        NotificationRequestQueries::DeleteWhere[ids]
        NotificationRequestQueries::DeleteWhere[account_id,from_account_id]
        NotificationQueries::DeleteWhere[account_id,from_account_id]
        NotificationQueries::DeleteWhere[account_id,from_account_ids]
      ).freeze,
      fasp_push_write: %w(
        FaspProviderQueries::Insert
        FaspProviderQueries::Update
        FaspProviderQueries::Delete
        FaspCapabilityQueries::Insert
        FaspCapabilityQueries::Update
        FaspCapabilityQueries::UpdateEnabledWhere
        FaspCapabilityQueries::Delete
        FaspCapabilityQueries::DeleteForProvider
        FaspCapabilityQueries::DeleteForProviderExceptNames
        WebPushSubscriptionQueries::Insert
        WebPushSubscriptionQueries::Update
        WebPushSubscriptionQueries::Delete
        WebPushSubscriptionQueries::DeleteForTokens
        WebPushSubscriptionQueries::DeleteForApplication
      ).freeze,
      backup_import_write: %w(
        BackupQueries::Insert
        BackupQueries::Update
        BackupQueries::Delete
        BackupQueries::DeleteWhere
        BulkImportQueries::Insert
        BulkImportQueries::Update
        BulkImportQueries::Schedule
        BulkImportQueries::Cancel
        BulkImportQueries::StartScheduled
        BulkImportQueries::FinishProcessing
        BulkImportQueries::FailedRow
        BulkImportQueries::ImportedRow
        BulkImportQueries::ExpireBatch BulkImportQueries::ExpireBatch[unconfirmed]
        BulkImportQueries::Delete
        BulkImportQueries::DeleteWhere
        BulkImportRowQueries::Insert
        BulkImportRowQueries::Delete
        BulkImportRowQueries::DeleteWhere
        BulkImportRowQueries::DeleteForImport
      ).freeze,
      user_invite_request_write: %w(
        UserInviteRequestQueries::Insert
        UserInviteRequestQueries::InsertWithId
        UserInviteRequestQueries::Delete
        UserInviteRequestQueries::DeleteByUser
      ).freeze,
      account_reach_filter_write: %w(
        AccountReachFilterQueries::Insert
        AccountReachFilterQueries::InsertWithId
        AccountReachFilterQueries::UpdateAll
        AccountReachFilterQueries::Delete
        AccountReachFilterQueries::DeleteByAccountId
      ).freeze,
      keypair_write: %w(
        KeypairQueries::Insert
        KeypairQueries::InsertWithId
        KeypairQueries::UpdateAll
        KeypairQueries::UpsertRemote
        KeypairQueries::Delete
        KeypairQueries::DeleteByIds
        KeypairQueries::DeleteByAccountId
      ).freeze,
      account_statuses_cleanup_policy_write: %w(
        StatusCleanup::Queries::Insert
        StatusCleanup::Queries::InsertWithId
        StatusCleanup::Queries::UpdateAll
        StatusCleanup::Queries::Delete
        StatusCleanup::Queries::DeleteByAccountId
      ).freeze,
      account_stat_write: %w(
        AccountStatQueries::ReassignAccount
        AccountStatQueries::Insert
        AccountStatQueries::InsertWithId
        AccountStatQueries::UpdateAll
        AccountStatQueries::Delete
        AccountStatQueries::DeleteByIds
        AccountStatQueries::DeleteByAccountId
        AccountStatQueries::UpsertStatusesCount
        AccountStatQueries::UpsertFollowingCount
        AccountStatQueries::UpsertFollowersCount
      ).freeze,
      doorkeeper_write: %w(
        DoorkeeperQueries::ApplicationQueries::Insert
        DoorkeeperQueries::ApplicationQueries::InsertWithId
        DoorkeeperQueries::ApplicationQueries::UpdateAll
        DoorkeeperQueries::ApplicationQueries::UpdateNameByIds
        DoorkeeperQueries::ApplicationQueries::Delete
        DoorkeeperQueries::ApplicationQueries::DeleteByIds
        DoorkeeperQueries::AccessTokenQueries::Insert
        DoorkeeperQueries::AccessTokenQueries::InsertWithId
        DoorkeeperQueries::AccessTokenQueries::UpdateAll
        DoorkeeperQueries::AccessTokenQueries::FindForUpdate
        DoorkeeperQueries::AccessTokenQueries::FindByApplicationForUpdate
        DoorkeeperQueries::AccessTokenQueries::Delete
        DoorkeeperQueries::AccessTokenQueries::DeleteByIds
        DoorkeeperQueries::AccessTokenQueries::DeleteByApplicationId
        DoorkeeperQueries::AccessTokenQueries::DeleteExpired
        DoorkeeperQueries::AccessTokenQueries::DeleteRevoked
        DoorkeeperQueries::AccessTokenQueries::TouchRevokedByIds
        DoorkeeperQueries::AccessTokenQueries::RevokeForOwner
        DoorkeeperQueries::AccessTokenQueries::RevokeForApplicationOwner
        DoorkeeperQueries::AccessTokenQueries::RevokeForApplication
        DoorkeeperQueries::AccessTokenQueries::ClearLastUsedIp
        DoorkeeperQueries::AccessGrantQueries::Insert
        DoorkeeperQueries::AccessGrantQueries::InsertWithId
        DoorkeeperQueries::AccessGrantQueries::UpdateAll
        DoorkeeperQueries::AccessGrantQueries::FindForUpdate
        DoorkeeperQueries::AccessGrantQueries::Delete
        DoorkeeperQueries::AccessGrantQueries::DeleteByIds
        DoorkeeperQueries::AccessGrantQueries::DeleteByApplicationId
        DoorkeeperQueries::AccessGrantQueries::DeleteExpired
        DoorkeeperQueries::AccessGrantQueries::DeleteRevoked
        DoorkeeperQueries::AccessGrantQueries::TouchRevokedByIds
        DoorkeeperQueries::AccessGrantQueries::RevokeForOwner
        DoorkeeperQueries::AccessGrantQueries::RevokeForApplicationOwner
        DoorkeeperQueries::AccessGrantQueries::RevokeForApplication
      ).freeze,
      moderation_write: %w(
        ModerationSubscriptionQueries::Insert
        ModerationSubscriptionQueries::Update
        ModerationSubscriptionQueries::Touch
        ModerationSubscriptionQueries::Delete
        ModerationSubscriptionAdvisoryQueries::Insert
        ModerationSubscriptionAdvisoryQueries::Upsert
        ModerationSubscriptionAdvisoryQueries::Delete
        ModerationSubscriptionAdvisoryQueries::DeleteWhere
        ModerationSubscriptionAdvisoryQueries::DeleteForSubscription
      ).freeze,
      suggestion_dismissal_write: %w(FollowRecommendationMuteQueries::Insert).freeze,
      follow_recommendation_write: %w(
        FollowRecommendationQueries::Insert
        FollowRecommendationQueries::Upsert
        FollowRecommendationQueries::MarkStale
        FollowRecommendationQueries::Refresh
        FollowRecommendationQueries::DeleteStale
        FollowRecommendationQueries::DeleteWhere
        FollowRecommendationSuppressionQueries::Insert
        FollowRecommendationSuppressionQueries::UpdateAccountId
        FollowRecommendationSuppressionQueries::Delete
        FollowRecommendationSuppressionQueries::DeleteWhere
      ).freeze,
      move_worker: %w(
        MoveWorkerQueries::ReassignFollows
      ).freeze,
      account_purge: %w(
        AccountPurgeQueries::PreserveReported
        AccountPurgeQueries::DecrementFavourites
        AccountPurgeQueries::DeleteMentions
        AccountPurgeQueries::DeletePolls
        AccountPurgeQueries::DeleteSentNotifications
        AccountPurgeQueries::DeleteSentRequests
        AccountPurgeQueries::DeleteAccountNotes
        AccountPurgeQueries::DeleteAccountPins
        AccountPurgeQueries::DeleteConversations
        AccountPurgeQueries::DeleteDomainBlocks
        AccountPurgeQueries::DeleteMigrations
        AccountPurgeQueries::DeleteNotifications
        AccountPurgeQueries::DeleteStatusPins
        AccountPurgeQueries::DeleteGeneratedAnnualReports
      ).freeze,
      status_removal: %w(
        BatchedRemoveStatusQueries::DeleteVacuumedStatuses
        BatchedRemoveStatusQueries::DeleteStatusesByIds
        BatchedRemoveStatusQueries::DeletePreviewCardsStatusesByStatusIds
      ).freeze,
    }.freeze
    config.qsql.allowed_writes = config.x.qsql_direct_write_grants.values.flatten.uniq.freeze

    # Please, add to the `ignore` list any other `lib` subdirectories that do
    # not contain `.rb` files, or that should not be reloaded or eager loaded.
    # Common ones are `templates`, `generators`, or `middleware`, for example.
    # config.autoload_lib(ignore: %w(assets tasks templates generators))
    # TODO: We should enable this eventually, but for now there are many things
    # in the wrong path from the perspective of zeitwerk.

    # Configuration for the application, engines, and railties goes here.
    #
    # These settings can be overridden in specific environments using the files
    # in config/environments, which are processed later.
    #
    # config.time_zone = "Central Time (US & Canada)"
    # config.eager_load_paths << Rails.root.join("extras")

    # config.paths.add File.join('app', 'api'), glob: File.join('**', '*.rb')
    # config.autoload_paths += Dir[Rails.root.join('app', 'api', '*')]

    config.active_job.queue_adapter = :sidekiq
    config.active_job.custom_serializers << Mastodon::PlainModelSerializer

    config.action_mailer.deliver_later_queue_name = 'mailers'
    config.action_mailer.preview_paths << Rails.root.join('spec', 'mailers', 'previews')

    # We use our own middleware for this
    config.public_file_server.enabled = false

    config.middleware.use Rack::Deflater if ENV['RACK_COMPRESS'] == 'true'
    config.middleware.use Mastodon::Middleware::PublicFileServer if Rails.env.local? || ENV['RAILS_SERVE_STATIC_FILES'] == 'true'
    config.middleware.use MastodonRequestThrottle
    config.middleware.use Mastodon::Middleware::SocketCleanup

    config.before_configuration do
      require 'mastodon/redis_configuration'
      ::REDIS_CONFIGURATION = Mastodon::RedisConfiguration.new

      require_relative '../lib/paperclip/vips_lazy_thumbnail'
    end

    config.x.cache_buster = config_for(:cache_buster)
    config.x.captcha = config_for(:captcha)
    config.x.email = config_for(:email)
    config.x.mastodon = config_for(:mastodon)
    config.x.omniauth = config_for(:omniauth)
    config.x.translation = config_for(:translation)
    config.x.vapid = config_for(:vapid)

    if ENV.fetch('QUERY_LOG_TAGS_ENABLED', 'false') == 'true'
      config.active_record.query_log_tags_enabled = ENV.fetch('QUERY_LOG_TAGS_ENABLED', 'false') == 'true'
      config.active_record.query_log_tags = [:namespaced_controller, :action, :sidekiq_job_class]
    end

    config.to_prepare do
      if defined?(ActiveRecord::Base)
        Doorkeeper::Application.include ApplicationExtension if Doorkeeper::Application < ActiveRecord::Base
        Doorkeeper::AccessGrant.include AccessGrantExtension if Doorkeeper::AccessGrant < ActiveRecord::Base
        Doorkeeper::AccessToken.include AccessTokenExtension if Doorkeeper::AccessToken < ActiveRecord::Base
      end
      Devise::FailureApp.include AbstractController::Callbacks
      Devise::FailureApp.include Localized
    end
  end
end
