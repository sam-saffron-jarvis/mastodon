# frozen_string_literal: true

require 'rails_helper'

RSpec.describe BulkImportRowService do
  subject { described_class.new }

  let(:account)    { Fabricate(:account) }
  let(:import)     { Fabricate(:bulk_import, account: account, type: import_type) }
  let(:import_row) { Fabricate(:bulk_import_row, bulk_import: import, data: data) }

  describe '#call' do
    context 'when importing a follow' do
      let(:import_type)    { 'following' }
      let(:target_account) { Fabricate(:account) }
      let(:service_double) { instance_double(FollowService, call: nil) }
      let(:data) do
        { 'acct' => target_account.acct }
      end

      before do
        allow(FollowService).to receive(:new).and_return(service_double)
      end

      it 'calls FollowService with the expected arguments and returns true' do
        expect(subject.call(import_row)).to be true

        expect(service_double).to have_received(:call).with(account, target_account, { reblogs: nil, notify: nil, languages: nil })
      end
    end

    context 'when importing a block' do
      let(:import_type)    { 'blocking' }
      let(:target_account) { Fabricate(:account) }
      let(:service_double) { instance_double(BlockService, call: nil) }
      let(:data) do
        { 'acct' => target_account.acct }
      end

      before do
        allow(BlockService).to receive(:new).and_return(service_double)
      end

      it 'calls BlockService with the expected arguments and returns true' do
        expect(subject.call(import_row)).to be true

        expect(service_double).to have_received(:call).with(account, target_account)
      end
    end

    context 'when importing a mute' do
      let(:import_type)    { 'muting' }
      let(:target_account) { Fabricate(:account) }
      let(:service_double) { instance_double(MuteService, call: nil) }
      let(:data) do
        { 'acct' => target_account.acct }
      end

      before do
        allow(MuteService).to receive(:new).and_return(service_double)
      end

      it 'calls MuteService with the expected arguments and returns true' do
        expect(subject.call(import_row)).to be true

        expect(service_double).to have_received(:call).with(account, target_account, { notifications: nil })
      end
    end

    context 'when importing a bookmark' do
      let(:import_type) { 'bookmarks' }
      let(:data) do
        { 'uri' => ActivityPub::TagManager.instance.uri_for(target_status) }
      end

      context 'when the status is public' do
        let(:target_status) { Fabricate(:status) }

        it 'bookmarks the status and returns true' do
          expect(subject.call(import_row)).to be true
          expect(account.bookmarked?(target_status)).to be true
        end
      end

      context 'when the status is not accessible to the user' do
        let(:target_status) { Fabricate(:status, visibility: :direct) }

        it 'does not bookmark the status and returns false' do
          expect(subject.call(import_row)).to be false
          expect(account.bookmarked?(target_status)).to be false
        end
      end

      context 'when the local target is missing' do
        let(:target_status) { Fabricate(:status) }
        let(:data) do
          uri = Addressable::URI.parse(ActivityPub::TagManager.instance.uri_for(target_status))
          uri.host = uri.host.upcase
          uri.fragment = 'import-fragment'
          { 'uri' => uri.to_s.sub(/#{target_status.id}(?=#)/, '987654321') }
        end

        it 'does not resolve the URI remotely', :aggregate_failures do
          manager = ActivityPub::TagManager.instance
          allow(manager).to receive(:uri_to_resource).and_call_original
          allow(ActivityPub::FetchRemoteStatusService).to receive(:new)

          expect(subject.call(import_row)).to be false
          expect(manager).to have_received(:uri_to_resource).with(data['uri'], Status).once
          expect(ActivityPub::FetchRemoteStatusService).to_not have_received(:new)
        end
      end

      context 'when the remote target is missing locally' do
        let(:data) { { 'uri' => 'https://remote.invalid:8443/objects/1#detail' } }
        let(:fetcher) { instance_spy(ActivityPub::FetchRemoteStatusService, call: nil) }

        it 'fetches the exact original URI', :aggregate_failures do
          allow(ActivityPub::FetchRemoteStatusService).to receive(:new).and_return(fetcher)

          expect(subject.call(import_row)).to be false
          expect(fetcher).to have_received(:call).with(data['uri']).once
        end
      end

      context 'when the stored URI is nil' do
        let(:data) { { 'uri' => nil } }

        it 'still raises before attempting the resource lookup', :aggregate_failures do
          manager = ActivityPub::TagManager.instance
          allow(manager).to receive(:uri_to_resource).and_call_original

          expect { subject.call(import_row) }.to raise_error(NoMethodError) { |error| expect(error.name).to eq(:normalized_host) }
          expect(manager).to_not have_received(:uri_to_resource)
        end
      end
    end

    context 'when importing a list row' do
      let(:import_type) { 'lists' }
      let(:target_account) { Fabricate(:account) }
      let(:list_name) { 'my list' }
      let(:data) do
        { 'acct' => target_account.acct, 'list_name' => list_name }
      end

      shared_examples 'common behavior' do
        shared_examples 'row import success and list addition' do
          it 'returns true and adds the target account to the list' do
            result = nil
            expect { result = subject.call(import_row) }
              .to change { result }.from(nil).to(true)
              .and add_target_account_to_list
          end
        end

        context 'when the target account is already followed' do
          before do
            account.follow!(target_account)
          end

          it_behaves_like 'row import success and list addition'
        end

        context 'when the user already requested to follow the target account' do
          before do
            account.request_follow!(target_account)
          end

          it_behaves_like 'row import success and list addition'
        end

        context 'when the target account is neither followed nor requested' do
          it_behaves_like 'row import success and list addition'
        end

        context 'when the target account is the user themself' do
          let(:target_account) { account }

          it_behaves_like 'row import success and list addition'
        end

        def add_target_account_to_list
          change { target_account_on_list? }
            .from(false)
            .to(true)
        end

        def target_account_on_list?
          ListQueries.db do |db|
            ListQueries::MembershipExistsForAccountTitle.call(db, account_id: target_account.id, title: list_name)
          end.present?
        end
      end

      context 'when the list does not exist yet' do
        it_behaves_like 'common behavior'
      end

      context 'when the list exists' do
        before do
          Fabricate(:list, account: account, title: list_name)
        end

        it_behaves_like 'common behavior'

        it 'does not create a new list' do
          account.follow!(target_account)

          expect { subject.call(import_row) }.to_not(change { Lists::List.count_with_title(list_name) })
        end
      end
    end
  end
end
