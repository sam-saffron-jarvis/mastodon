# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ProcessMentionsService do
  subject { described_class.new }

  let(:account) { Fabricate(:account, username: 'alice') }

  it 'commits update effects for an unchanged scan without rewriting the post', :aggregate_failures do
    status = Fabricate(:status, account: account, text: 'No mentions').reload
    expect(Posting::Queries::ReviseContent).not_to receive(:call)
    expect(Posting::Updated).to receive(:call).with(status).once.and_call_original

    expect { subject.call(status) }.not_to change { status.reload.updated_at }
  end

  it 'reuses the scan transaction for an unchanged update effect' do
    status = Fabricate(:status, account: account, text: 'No mentions').reload
    allow(Posting::Updated).to receive(:call)
    expect(Status).to receive(:write).once.and_call_original

    subject.call(status)
  end

  it 'silences a removed mention without losing the previous recipient’s row', :aggregate_failures do
    status = Fabricate(:status, account: account, text: 'No mentions now')
    mention = Fabricate(:mention, status: status, silent: false)

    expect { subject.call(status.reload) }.to change { mention.reload.silent? }.from(false).to(true)
    expect(status.reload.active_mentions).to be_empty
    expect(status.mentions.map(&:id)).to eq([mention.id])
  end

  context 'when mentions contain blocked accounts' do
    let!(:non_blocked_account)          { Fabricate(:account) }
    let!(:individually_blocked_account) { Fabricate(:account) }
    let!(:domain_blocked_account)       { Fabricate(:account, domain: 'evil.com', protocol: :activitypub) }
    let(:status) { Fabricate(:status, account: account, text: "Hello @#{non_blocked_account.acct} @#{individually_blocked_account.acct} @#{domain_blocked_account.acct}", visibility: :public) }

    before do
      account.block!(individually_blocked_account)
      account.block_domain!(domain_blocked_account.domain)
    end

    it 'creates a mention to the non-blocked account but not the individually or domain blocked accounts' do
      expect { subject.call(status) }
        .to create_mention_for_non_blocked
        .and skip_mention_for_individual
        .and skip_mention_for_domain_blocked
    end

    def create_mention_for_non_blocked
      change { Mention.for_status(status.id).count { |mention| mention.account_id == non_blocked_account.id } }.to(1)
    end

    def skip_mention_for_individual
      not_change { Mention.for_status(status.id).count { |mention| mention.account_id == individually_blocked_account.id } }.from(0)
    end

    def skip_mention_for_domain_blocked
      not_change { Mention.for_status(status.id).count { |mention| mention.account_id == domain_blocked_account.id } }.from(0)
    end
  end

  context 'with resolving a mention to a remote account' do
    let(:status) { Fabricate(:status, account: account, text: "Hello @#{remote_user.acct}", visibility: :public) }

    context 'with ActivityPub' do
      context 'with a valid remote user' do
        let!(:remote_user) { Fabricate(:account, username: 'remote_user', protocol: :activitypub, domain: 'example.com', inbox_url: 'http://example.com/inbox') }

        it 'creates a mention' do
          subject.call(status)

          expect(Mention.for_status(status.id).count { |mention| mention.account_id == remote_user.id }).to eq 1
        end
      end

      context 'when mentioning a user several times when not saving records' do
        let!(:remote_user) { Fabricate(:account, username: 'remote_user', protocol: :activitypub, domain: 'example.com', inbox_url: 'http://example.com/inbox') }
        let(:status)       { Fabricate.build(:status, account: account, text: "Hello @#{remote_user.acct} @#{remote_user.acct} @#{remote_user.acct}", visibility: :public) }

        it 'creates exactly one mention' do
          subject.call(status)

          expect(status.mentions.size).to eq 1
        end
      end

      context 'with an IDN domain' do
        let!(:remote_user) { Fabricate(:account, username: 'sneak', protocol: :activitypub, domain: 'xn--hresiar-mxa.ch', inbox_url: 'http://example.com/inbox') }
        let!(:status) { Fabricate(:status, account: account, text: 'Hello @sneak@hæresiar.ch') }

        it 'creates a mention' do
          subject.call(status)

          expect(Mention.for_status(status.id).count { |mention| mention.account_id == remote_user.id }).to eq 1
        end
      end

      context 'with an IDN TLD' do
        let!(:remote_user) { Fabricate(:account, username: 'foo', protocol: :activitypub, domain: 'xn--y9a3aq.xn--y9a3aq', inbox_url: 'http://example.com/inbox') }
        let!(:status) { Fabricate(:status, account: account, text: 'Hello @foo@հայ.հայ') }

        it 'creates a mention' do
          subject.call(status)

          expect(Mention.for_status(status.id).count { |mention| mention.account_id == remote_user.id }).to eq 1
        end
      end
    end

    context 'with a Temporarily-unreachable ActivityPub user' do
      let!(:remote_user) { Fabricate(:account, username: 'remote_user', protocol: :activitypub, domain: 'example.com', inbox_url: 'http://example.com/inbox', last_webfingered_at: nil) }

      before do
        stub_request(:get, 'https://example.com/.well-known/host-meta').to_return(status: 404)
        stub_request(:get, 'https://example.com/.well-known/webfinger?resource=acct:remote_user@example.com').to_return(status: 500)
      end

      it 'creates a mention' do
        subject.call(status)

        expect(Mention.for_status(status.id).count { |mention| mention.account_id == remote_user.id }).to eq 1
      end
    end
  end
end
