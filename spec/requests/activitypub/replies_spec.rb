# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'ActivityPub Replies' do
  let(:status) { Fabricate(:status, visibility: parent_visibility) }
  let(:remote_account) { Fabricate(:account, domain: 'foobar.com') }
  let(:remote_reply_id) { 'https://foobar.com/statuses/1234' }
  let(:remote_reply_status) { Fabricate(:status, account: remote_account, thread: status, visibility: :public, uri: remote_reply_id) }
  let(:remote_querier) { nil }

  shared_examples 'common behavior' do
    context 'when status is private' do
      let(:parent_visibility) { :private }

      it 'returns http not found' do
        subject

        expect(response)
          .to have_http_status(404)
      end
    end

    context 'when status is direct' do
      let(:parent_visibility) { :direct }

      it 'returns http not found' do
        subject

        expect(response)
          .to have_http_status(404)
      end
    end
  end

  shared_examples 'disallowed access' do
    context 'when status is public' do
      let(:parent_visibility) { :public }

      it 'returns http not found' do
        subject

        expect(response)
          .to have_http_status(404)
      end
    end

    it_behaves_like 'common behavior'
  end

  shared_examples 'allowed access' do
    context 'when account is permanently suspended' do
      let(:parent_visibility) { :public }

      before do
        AccountLifecycle::Availability.suspend!(status.account)
        status.account.deletion_request.destroy
      end

      it 'returns http gone' do
        subject

        expect(response)
          .to have_http_status(410)
      end
    end

    context 'when account is temporarily suspended' do
      let(:parent_visibility) { :public }

      before { AccountLifecycle::Availability.suspend!(status.account) }

      it 'returns http forbidden' do
        subject

        expect(response)
          .to have_http_status(403)
      end
    end

    context 'when account is permanently deleted' do
      let(:parent_visibility) { :public }

      before do
        AccountLifecycle::Availability.request_deletion!(status.account)
        status.account.deletion_request.destroy
      end

      it 'returns http gone' do
        subject

        expect(response)
          .to have_http_status(410)
      end
    end

    context 'when account is pending deletion' do
      let(:parent_visibility) { :public }

      before do
        AccountLifecycle::Availability.request_deletion!(status.account)
      end

      it 'returns http forbidden' do
        subject

        expect(response)
          .to have_http_status(403)
      end
    end

    context 'when status is public' do
      let(:parent_visibility) { :public }

      it 'returns http success and correct media type' do
        subject

        expect(response)
          .to have_http_status(200)
          .and have_cacheable_headers

        expect(response.media_type)
          .to eq 'application/activity+json'
      end

      context 'without `only_other_accounts` param' do
        it "returns items with thread author's replies" do
          subject

          expect(response.parsed_body)
            .to include(
              first: be_a(Hash).and(
                include(
                  items: be_an(Array)
                    .and(have_attributes(size: 1))
                    .and(all(satisfy { |item| targets_public_collection?(item) }))
                )
              )
            )
        end

        context 'when there are few self-replies' do
          it 'points next to replies from other people' do
            subject

            expect(response.parsed_body)
              .to include(
                first: be_a(Hash).and(
                  include(
                    next: satisfy { |value| (parsed_uri_query_values(value) & %w(only_other_accounts=true page=true)).any? }
                  )
                )
              )
          end
        end

        context 'when there are many self-replies' do
          before do
            10.times { Fabricate(:status, account: status.account, thread: status, visibility: :public) }
          end

          it 'points next to other self-replies' do
            subject

            expect(response.parsed_body)
              .to include(
                first: be_a(Hash).and(
                  include(
                    next: satisfy { |value| (parsed_uri_query_values(value) & %w(only_other_accounts=false page=true)).any? }
                  )
                )
              )
          end
        end
      end

      context 'with `only_other_accounts` param' do
        let(:only_other_accounts) { 'true' }

        it 'returns items with other public or unlisted replies and correctly inlines replies and uses IDs' do
          subject

          expect(response.parsed_body)
            .to include(
              first: be_a(Hash).and(
                include(items: be_an(Array).and(have_attributes(size: 3)))
              )
            )

          # Only inline replies that are local and public, or unlisted
          expect(inlined_replies)
            .to all(satisfy { |item| targets_public_collection?(item) })
            .and all(satisfy { |item| ActivityPub::TagManager.instance.local_uri?(item[:id]) })

          # Use ids for remote replies
          expect(remote_replies)
            .to all(satisfy { |item| item.is_a?(String) && !ActivityPub::TagManager.instance.local_uri?(item) })
        end

        context 'when there are few replies' do
          it 'does not have a next page' do
            subject

            expect(response.parsed_body)
              .to include(
                first: be_a(Hash).and(not_include(next: be_present))
              )
          end
        end

        context 'when there are many replies' do
          before do
            10.times { Fabricate(:status, thread: status, visibility: :public) }
          end

          it 'points next to other replies' do
            subject

            expect(response.parsed_body)
              .to include(
                first: be_a(Hash).and(
                  include(
                    next: satisfy { |value| (parsed_uri_query_values(value) & %w(only_other_accounts=true page=true)).any? }
                  )
                )
              )
          end
        end
      end
    end

    it_behaves_like 'common behavior'
  end

  before do
    stub_const 'ActivityPub::RepliesController::DESCENDANTS_LIMIT', 5

    Fabricate.times(2, :status, thread: status, visibility: :public)
    Fabricate(:status, thread: status, visibility: :private)
    Fabricate(:status, account: status.account, thread: status, visibility: :public)
    Fabricate(:status, account: status.account, thread: status, visibility: :private)

    remote_reply_status
  end

  describe 'GET #index' do
    let(:only_other_accounts) { nil }

    context 'with a self-reply cursor' do
      let(:parent_visibility) { :public }

      it 'continues after the cursor and then switches to other authors', :aggregate_failures do
        cursor = Fabricate(:status, account: status.account, thread: status)
        Fabricate(:status, thread: status)
        first = Fabricate(:status, account: status.account, thread: status, visibility: :unlisted)
        last = Fabricate(:status, account: status.account, thread: status)
        Fabricate(:status, account: status.account, thread: status, visibility: :direct)
        path = account_status_replies_path(account_username: status.account.username, status_id: status.id, page: true, min_id: cursor.id)

        get path

        tag_manager = ActivityPub::TagManager.instance
        expect(response).to have_http_status(200)
        expect(response.parsed_body[:items].pluck(:id)).to eq([first, last].map { |reply| tag_manager.uri_for(reply) })
        expect(response.parsed_body[:next]).to eq(tag_manager.replies_uri_for(status, page: true, only_other_accounts: true))
      end
    end

    context 'with a parent belonging to another account' do
      let(:parent_visibility) { :public }

      it 'does not expose the parent or its replies' do
        get account_status_replies_path(account_username: Fabricate(:account).username, status_id: status.id)

        expect(response).to have_http_status(404)
      end
    end

    context 'when listing replies by other accounts' do
      let(:parent_visibility) { :public }

      it 'excludes replies from suspended accounts and accounts pending deletion', :aggregate_failures do
        suspended = Fabricate(:status, thread: status)
        deleted = Fabricate(:status, thread: status)
        AccountLifecycle::Availability.suspend!(suspended.account)
        AccountLifecycle::Availability.request_deletion!(deleted.account)
        get account_status_replies_path(account_username: status.account.username, status_id: status.id, only_other_accounts: true, min_id: remote_reply_status.id - 1)

        expect(response).to have_http_status(200)
        expect(response.parsed_body.dig(:first, :items)).to eq([remote_reply_id])
      end
    end

    context 'with no signature' do
      subject { get account_status_replies_path(account_username: status.account.username, status_id: status.id, only_other_accounts: only_other_accounts) }

      it_behaves_like 'allowed access'
    end

    context 'with no signature and requesting the numeric AP path' do
      subject { get ap_account_status_replies_path(account_id: status.account_id, status_id: status.id, only_other_accounts: only_other_accounts) }

      it_behaves_like 'allowed access'
    end

    context 'with signature' do
      subject { get account_status_replies_path(account_username: status.account.username, status_id: status.id, only_other_accounts: only_other_accounts), headers: nil, sign_with: remote_querier }

      let(:remote_querier) { Fabricate(:account, domain: 'example.com') }

      it_behaves_like 'allowed access'

      context 'when signed request account is blocked' do
        before { status.account.block!(remote_querier) }

        it_behaves_like 'disallowed access'
      end

      context 'when signed request account is domain blocked' do
        before { status.account.block_domain!(remote_querier.domain) }

        it_behaves_like 'disallowed access'
      end
    end
  end

  private

  def inlined_replies
    response
      .parsed_body[:first][:items]
      .grep(Hash)
  end

  def remote_replies
    response
      .parsed_body[:first][:items]
      .grep_v(Hash)
  end

  def parsed_uri_query_values(uri)
    Addressable::URI
      .parse(uri)
      .query
      .split('&')
  end

  def ap_public_collection
    ActivityPub::TagManager::COLLECTIONS[:public]
  end

  def targets_public_collection?(item)
    item[:to].include?(ap_public_collection) || item[:cc].include?(ap_public_collection)
  end
end
