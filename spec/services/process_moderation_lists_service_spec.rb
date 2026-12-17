# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ProcessModerationListsService do
  subject { described_class.new }

  describe '#call' do
    let(:high_priority_subscription) { Fabricate(:moderation_subscription, priority: 0, retract_automatically: false) }
    let(:intermediate_priority_subscription) { Fabricate(:moderation_subscription, priority: 10, list_action: :accept) }
    let(:subscription_with_automatic_application) { Fabricate(:moderation_subscription, priority: 20, apply_automatically: true, retract_automatically: true) }
    let(:subscription_with_unsafe_application) { Fabricate(:moderation_subscription, priority: 21, apply_automatically: true, preserve_relationships: false, retract_automatically: false) }
    let(:subscription_with_unattributed_override) { Fabricate(:moderation_subscription, priority: 22, apply_automatically: true, override_unattributed: true) }
    let(:low_priority_subscription) { Fabricate(:moderation_subscription, priority: 30, retract_automatically: true) }

    let(:local_account) { Fabricate(:account) }

    before do
      Fabricate(:domain_block, domain: 'retracted-block.com', moderation_subscription: high_priority_subscription, severity: :suspend)
      Fabricate(:domain_block, domain: 'retract-me.com', moderation_subscription: low_priority_subscription, severity: :suspend)
      Fabricate(:domain_block, domain: 'carried-over-block.com', moderation_subscription: subscription_with_automatic_application, severity: :suspend)
      Fabricate(:domain_block, domain: 'upgradable-block.com', moderation_subscription: subscription_with_automatic_application, severity: :silence)
      Fabricate(:domain_block, domain: 'prevented-automatic-block-upgrade.org', moderation_subscription: subscription_with_automatic_application, severity: :silence)
      Fabricate(:domain_block, domain: 'bypassed-automatic-block-upgrade.org', moderation_subscription: subscription_with_unsafe_application, severity: :silence)
      Fabricate(:domain_block, domain: 'downgrade-block.org', severity: :suspend)
      Fabricate(:domain_block, domain: 'unattributed-upgradable-block.org', severity: :silence)
      Fabricate(:domain_block, domain: 'second-unattributed-upgradable-block.org', severity: :silence)

      # Remote followed users that prevent automatic block creation
      %w(prevented-automatic-block.org prevented-automatic-block-upgrade.org bypassed-automatic-block.org bypassed-automatic-block-upgrade.org).each do |domain|
        local_account.follow!(Fabricate(:account, domain: domain))
      end

      %w(example.com).each do |domain|
        ModerationSubscriptionAdvisory.create!(moderation_subscription_id: high_priority_subscription.id, action: :reject, target_type: :domain, target_key: domain)
      end

      %w(automatic-block.org upgradable-block.com prevented-automatic-block.org prevented-automatic-block-upgrade.org).each do |domain|
        ModerationSubscriptionAdvisory.create!(moderation_subscription_id: subscription_with_automatic_application.id, action: :reject, target_type: :domain, target_key: domain)
      end

      %w(bypassed-automatic-block.org bypassed-automatic-block-upgrade.org unattributed-upgradable-block.org).each do |domain|
        ModerationSubscriptionAdvisory.create!(moderation_subscription_id: subscription_with_unsafe_application.id, action: :reject, target_type: :domain, target_key: domain)
      end

      ModerationSubscriptionAdvisory.create!(moderation_subscription_id: subscription_with_unsafe_application.id, action: :limit, target_type: :domain, target_key: 'downgrade-block.org')

      ModerationSubscriptionAdvisory.create!(moderation_subscription_id: subscription_with_unattributed_override.id, action: :reject, target_type: :domain, target_key: 'second-unattributed-upgradable-block.org')

      %w(example.com good.org).each do |domain|
        ModerationSubscriptionAdvisory.create!(moderation_subscription_id: intermediate_priority_subscription.id, action: :accept, target_type: :domain, target_key: domain)
      end

      %w(example.com good.org evil.com carried-over-block.com).each do |domain|
        ModerationSubscriptionAdvisory.create!(moderation_subscription_id: low_priority_subscription.id, action: :reject, target_type: :domain, target_key: domain)
      end
    end

    it 'creates the expected suggestions and audit log entries' do
      expect { subject.call }
        .to change(ModerationSuggestion, :count)
        .and change { DomainBlock.exact_rule('upgradable-block.com').severity }.from('silence').to('suspend')
        .and change { DomainBlock.exact_rule('bypassed-automatic-block-upgrade.org').severity }.from('silence').to('suspend')
        .and change { DomainBlock.exists_for_domain?('retract-me.com') }.from(true).to(false)
        .and change { DomainBlock.exists_for_domain?('automatic-block.org') }.from(false).to(true)
        .and change { DomainBlock.exists_for_domain?('bypassed-automatic-block.org') }.from(false).to(true)
        .and change { DomainBlock.exact_rule('carried-over-block.com').moderation_subscription_id }.from(subscription_with_automatic_application.id).to(low_priority_subscription.id)
        .and change { DomainBlock.exact_rule('second-unattributed-upgradable-block.org').severity }.from('silence').to('suspend')
        .and(not_change { DomainBlock.exact_rule('unattributed-upgradable-block.org').severity })
        .and(not_change { DomainBlock.exact_rule('downgrade-block.org').severity })

      expect(Admin::ActionLog.count).to eq(6)
      entries = Admin::ActionLogFilter.new({}).recent(limit: 6)
      expect(entries.map { |entry| [entry.action.to_s, entry.target_type, entry.human_identifier, entry.moderation_subscription_id] })
        .to contain_exactly(
          ['destroy', 'DomainBlock', 'retract-me.com', low_priority_subscription.id],
          ['create', 'DomainBlock', 'automatic-block.org', subscription_with_automatic_application.id],
          ['update', 'DomainBlock', 'upgradable-block.com', subscription_with_automatic_application.id],
          ['create', 'DomainBlock', 'bypassed-automatic-block.org', subscription_with_unsafe_application.id],
          ['update', 'DomainBlock', 'bypassed-automatic-block-upgrade.org', subscription_with_unsafe_application.id],
          ['update', 'DomainBlock', 'second-unattributed-upgradable-block.org', subscription_with_unattributed_override.id]
        )

      stored = ApplicationRecord.with_connection do |connection|
        connection.select_rows('SELECT target_type, target_key, action, moderation_subscription_id FROM moderation_suggestions')
      end
      suggestions = stored.map do |type, key, action, subscription_id|
        [ModerationSuggestion::TARGET_TYPE_NAMES.fetch(type), key, ModerationSuggestion::ACTION_NAMES.fetch(action), subscription_id]
      end
      expect(suggestions)
        .to contain_exactly(
          ['domain', 'example.com', 'reject', high_priority_subscription.id],
          ['domain', 'good.org', 'reject', low_priority_subscription.id],
          ['domain', 'evil.com', 'reject', low_priority_subscription.id],
          ['domain', 'retracted-block.com', 'retract', high_priority_subscription.id],
          ['domain', 'prevented-automatic-block.org', 'reject', subscription_with_automatic_application.id],
          ['domain', 'prevented-automatic-block-upgrade.org', 'reject', subscription_with_automatic_application.id],
          ['domain', 'downgrade-block.org', 'limit', subscription_with_unsafe_application.id],
          ['domain', 'unattributed-upgradable-block.org', 'reject', subscription_with_unsafe_application.id]
        )
    end
  end

  it 'does not auto-apply a block that conflicts with a higher-priority allowance', :aggregate_failures do
    preferred = Fabricate(:moderation_subscription, priority: 0)
    automatic = Fabricate(:moderation_subscription, priority: 10, apply_automatically: true, preserve_relationships: false)
    allowance = Fabricate(:moderation_subscription_advisory, moderation_subscription: preferred, target_key: 'conflicting.example', action: :accept)
    Fabricate(:moderation_subscription_advisory, moderation_subscription: automatic, target_key: allowance.target_key, action: :reject)

    expect { subject.call }.not_to change { DomainBlock.exists_for_domain?(allowance.target_key) }.from(false)
    expect(ModerationSuggestion.for_target_action(target_type: 'domain', target_key: allowance.target_key, action: 'reject')).to have_attributes(moderation_subscription_id: automatic.id)
  end

  it 'groups all decisions with pending targets and omits targets with only dismissed suggestions' do
    subscription = Fabricate(:moderation_subscription)
    pending = Fabricate(:moderation_suggestion, moderation_subscription: subscription, target_type: :domain,
                                                 target_key: 'pending.example', action: :reject, state: :mailed)
    dismissed = Fabricate(:moderation_suggestion, moderation_subscription: subscription, target_type: :domain,
                                                   target_key: pending.target_key, action: :limit, state: :dismissed)
    Fabricate(:moderation_suggestion, moderation_subscription: subscription, target_type: :domain,
                                     target_key: 'dismissed.example', action: :reject, state: :dismissed)

    expect(ModerationSuggestion.review_groups).to eq({ ['domain', pending.target_key] => [pending, dismissed] })
    expect(ModerationSuggestion.pending_for_domain(pending.target_key)).to eq [pending]
  end

  it 'dismisses only the siblings of the applied suggestion and does not mail a decision from a stale snapshot' do
    selected = Fabricate(:moderation_suggestion, target_key: 'selected.example', action: :reject)
    sibling = Fabricate(:moderation_suggestion, target_key: selected.target_key, action: :limit)
    unrelated = Fabricate(:moderation_suggestion, target_key: 'unrelated.example', action: :reject)
    queued_ids = ModerationSuggestion.new_suggestion_ids

    selected.mark_as_applied!
    ModerationSuggestion.mark_mailed!(queued_ids)

    expect(selected.reload).to be_state_applied
    expect(sibling.reload).to be_state_dismissed
    expect(unrelated.reload).to be_state_mailed
  end
end
