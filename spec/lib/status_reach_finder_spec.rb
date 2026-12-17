# frozen_string_literal: true

require 'rails_helper'

RSpec.describe StatusReachFinder do
  describe '#inboxes' do
    context 'with a local status' do
      subject { described_class.new(status) }

      let(:parent_status) { nil }
      let(:visibility) { :public }
      let(:alice) { Fabricate(:account, username: 'alice') }
      let(:status) { Fabricate(:status, account: alice, thread: parent_status, visibility: visibility) }

      context 'when replying publicly to a local account' do
        let(:parent_status) { Fabricate(:status) }

        it 'keeps both follower audiences, applying domain exclusions only to the parent audience' do
          author_fan = Fabricate(:account, domain: 'blocked.test', protocol: :activitypub, inbox_url: 'https://blocked.test/author')
          parent_fan = Fabricate(:account, domain: 'other.test', protocol: :activitypub, inbox_url: 'https://other.test/parent')
          blocked = Fabricate(:account, domain: 'blocked.test', protocol: :activitypub, inbox_url: 'https://blocked.test/parent')
          author_fan.follow!(alice)
          parent_fan.follow!(parent_status.account)
          blocked.follow!(parent_status.account)
          allow(alice).to receive(:excluded_from_timeline_domains).and_return(['blocked.test'])

          expect(subject.inboxes).to contain_exactly(author_fan.inbox_url, parent_fan.inbox_url)
        end
      end

      context 'when it contains mentions of remote accounts' do
        let(:bob) { Fabricate(:account, username: 'bob', domain: 'foo.bar', protocol: :activitypub, inbox_url: 'https://foo.bar/inbox') }

        before do
          status.build_mention(account: bob).save!
        end

        it 'includes the inbox of the mentioned account' do
          expect(subject.inboxes).to include 'https://foo.bar/inbox'
        end
      end

      context 'when it has been reblogged by a remote account' do
        let(:bob) { Fabricate(:account, username: 'bob', domain: 'foo.bar', protocol: :activitypub, inbox_url: 'https://foo.bar/inbox') }

        before do
          Status.new(account: bob, reblog: status).tap(&:save!)
        end

        it 'includes the inbox of the reblogger' do
          expect(subject.inboxes).to include 'https://foo.bar/inbox'
        end

        context 'when status is not public' do
          let(:visibility) { :private }

          it 'does not include the inbox of the reblogger' do
            expect(subject.inboxes).to_not include 'https://foo.bar/inbox'
          end
        end
      end

      it 'projects cascade-discarded boost authors without hydrating boost records', :aggregate_failures do
        discarded_author = Fabricate(:remote_account, protocol: :activitypub, inbox_url: 'https://discarded.test/inbox')
        visible_author = Fabricate(:remote_account, protocol: :activitypub, inbox_url: 'https://cascade.test/inbox')
        discarded = Status.new(account: discarded_author, reblog: status).tap(&:save!)
        Status.new(account: visible_author, reblog: status).tap(&:save!)
        discarded.discard!
        travel 1.second do
          status.discard!
        end

        expect(Reblogs::Queries::BoostsForRemoval).not_to receive(:call)
        expect(Reblogs::Queries::BoostAuthorsForRemoval).to receive(:call).with(anything, id: status.id, deleted_at: status.deleted_at).once.and_call_original
        expect(subject.inboxes).to contain_exactly(visible_author.inbox_url)
      end

      context 'when it has been favourited by a remote account' do
        let(:bob) { Fabricate(:account, username: 'bob', domain: 'foo.bar', protocol: :activitypub, inbox_url: 'https://foo.bar/inbox') }

        before do
          FavouriteRepository.create!(account: bob, status: status)
        end

        it 'includes the inbox of the favouriter' do
          expect(subject.inboxes).to include 'https://foo.bar/inbox'
        end

        context 'when status is not public' do
          let(:visibility) { :private }

          it 'does not include the inbox of the favouriter' do
            expect(subject.inboxes).to_not include 'https://foo.bar/inbox'
          end
        end
      end

      context 'when it has been replied to by a remote account' do
        let(:bob) { Fabricate(:account, username: 'bob', domain: 'foo.bar', protocol: :activitypub, inbox_url: 'https://foo.bar/inbox') }

        before do
          Status.new(account: bob, thread: status, text: 'Hoge').tap(&:save!)
        end

        it 'includes the inbox of the replier' do
          expect(subject.inboxes).to include 'https://foo.bar/inbox'
        end

        context 'when status is not public' do
          let(:visibility) { :private }

          it 'does not include the inbox of the replier' do
            expect(subject.inboxes).to_not include 'https://foo.bar/inbox'
          end
        end
      end

      context 'when it is a reply to a remote account' do
        let(:bob) { Fabricate(:account, username: 'bob', domain: 'foo.bar', protocol: :activitypub, inbox_url: 'https://foo.bar/inbox') }
        let(:parent_status) { Fabricate(:status, account: bob) }

        it 'includes the inbox of the replied-to account' do
          expect(subject.inboxes).to include 'https://foo.bar/inbox'
        end

        context 'when status is not public and replied-to account is not mentioned' do
          let(:visibility) { :private }

          it 'does not include the inbox of the replied-to account' do
            expect(subject.inboxes).to_not include 'https://foo.bar/inbox'
          end
        end
      end
    end
  end
end
