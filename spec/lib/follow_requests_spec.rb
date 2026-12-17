# frozen_string_literal: true

require 'rails_helper'

RSpec.describe FollowRequests do
  let(:source) { Fabricate(:account) }
  let(:target) { Fabricate(:account, locked: true) }
  let(:request) { source.request_follow!(target, reblogs: false, notify: true, languages: %w(en fr), uri: 'https://example.test/follow/1') }

  describe '.authorize!' do
    it 'transfers the same list membership, preserves options, updates both counters and queues ordered merges' do
      list = Fabricate(:list, account: source)
      request
      list.add_members!(target)
      membership_id = Lists::Membership.for_list(list.id).sole.id
      notification = Fabricate(:notification, account: target, activity: request, type: :follow_request)
      MergeWorker.clear

      described_class.authorize!(request)

      follow = Follow.each_outgoing(source.id).to_a.sole
      expect(follow).to have_attributes(show_reblogs: false, notify: true, languages: %w(en fr), uri: request.uri)
      expect(Lists::Membership.for_list(list.id).sole).to have_attributes(id: membership_id, follow_request_id: nil, follow_id: follow.id)
      expect([source.reload.following_count, target.reload.followers_count]).to eq([1, 1])
      expect(MergeWorker.jobs.pluck('args')).to eq([[target.id, source.id, 'home'], [target.id, list.id, 'list']])
      expect(described_class.find(request.id)).to be_nil
      expect(Notifications.exists?(notification.id)).to be false
    end

    [true, false].each do |show_reblogs|
      it "passes through show_reblogs=#{show_reblogs}" do
        request = source.request_follow!(target, reblogs: show_reblogs)
        described_class.authorize!(request)
        expect(source.muting_reblogs?(target)).to eq(!show_reblogs)
      end
    end
  end

  describe '.destroy!' do
    it 'deletes the pending list membership, destroys its notification and reconsiders the notification request' do
      list = Fabricate(:list, account: source)
      request
      list.add_members!(target)
      notification = Fabricate(:notification, account: target, activity: request, type: :follow_request)
      notification_request = Fabricate(:notification_request, account: target, from_account: source, last_status: Fabricate(:status, account: source))

      described_class.destroy!(request)

      expect(Lists::Membership.for_list(list.id)).to be_empty
      expect(Notifications.exists?(notification.id)).to be false
      expect(NotificationRequests.exists?(notification_request.id)).to be false
      expect([source.reload.following_count, target.reload.followers_count]).to eq([0, 0])
    end
  end

  describe '.request!' do
    it 'does not overwrite a request URI or omitted options and does not charge rate limit on edit' do
      existing = source.request_follow!(target, reblogs: false, languages: ['en'], uri: 'first', rate_limit: true)
      result = source.request_follow!(target, notify: true, uri: 'ignored', rate_limit: true)

      expect(result).to have_attributes(id: existing.id, uri: 'first', show_reblogs: false, notify: true, languages: ['en'])
      expect(RateLimiter.new(source, family: :follows).to_headers.fetch('X-RateLimit-Remaining')).to eq('399')
    end

    it 'enforces the follow limit on create, but permits the explicit bypass' do
      source.update!(following_count: FollowLimitValidator::LIMIT)

      expect { source.request_follow!(target) }.to raise_error(ActiveRecord::RecordInvalid, /follow/)
      expect(source).to_not be_requested(target)
      expect { source.request_follow!(target, bypass_limit: true) }.to change { source.requested?(target) }.to(true)
    end

    it 'rejects invalid languages without changing a pending request' do
      request
      expect { source.request_follow!(target, languages: ['invalid-locale']) }.to raise_error(ActiveRecord::RecordInvalid)
      expect(described_class.find(request.id).languages).to eq(%w(en fr))
    end
  end

  describe 'legacy activity job arguments' do
    it 'resolves an existing request, suppresses a duplicate, and ignores a stale job' do
      worker = LocalNotificationWorker.new
      args = [target.id, request.id, 'FollowRequest', 'follow_request']
      2.times { worker.perform(*args) }

      notification = Notifications.for_activity(request)
      expect(notification).to have_attributes(account_id: target.id, activity_type: 'FollowRequest')
      expect(notification).to have_attributes(from_account_id: source.id, type: :follow_request)
      expect(notification.activity).to have_attributes(id: request.id)
      described_class.destroy!(request)
      expect(worker.perform(*args)).to be true
      expect(Notifications.exists?(notification.id)).to be false
    end
  end
end
