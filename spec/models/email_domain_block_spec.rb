# frozen_string_literal: true

require 'rails_helper'

RSpec.describe EmailDomainBlock do
  describe 'block?' do
    subject { described_class.block?(input) }

    let(:input) { nil }

    context 'when given an e-mail address' do
      let(:input) { "foo@#{domain}" }

      context 'with a top level domain' do
        let(:domain) { 'example.com' }

        it 'returns true if the domain is blocked' do
          Fabricate(:email_domain_block, domain: 'example.com')
          expect(subject).to be true
        end

        it 'returns false if the domain is not blocked' do
          Fabricate(:email_domain_block, domain: 'other-example.com')
          expect(subject).to be false
        end
      end

      context 'with a subdomain' do
        let(:domain) { 'mail.example.com' }

        it 'returns true if it is a subdomain of a blocked domain' do
          Fabricate(:email_domain_block, domain: 'example.com')
          expect(subject).to be true
        end
      end
    end

    context 'when given an array of domains' do
      let(:input) { %w(foo.com mail.foo.com) }

      it 'returns true if the domain is blocked' do
        Fabricate(:email_domain_block, domain: 'mail.foo.com')
        expect(subject).to be true
      end
    end

    context 'when given nil' do
      it { is_expected.to be false }
    end

    context 'when given empty string' do
      let(:input) { '' }

      it { is_expected.to be true }
    end
  end

  describe '.requires_approval?' do
    subject { described_class.requires_approval?(input, attempt_ip: IPAddr.new('100.100.100.100')) }

    let(:input) { nil }

    context 'with a matching block requiring approval' do
      let!(:email_domain_block) { Fabricate :email_domain_block, domain: input, allow_with_approval: true }

      let(:input) { 'host.example' }

      it 'returns true and records attempt' do
        expect do
          expect(subject).to be(true)
        end.to change { email_domain_block.history.get(Date.current).accounts }.by(1)
      end
    end

    it 'records attempts for both matching suffixes without touching deny-only rules' do
      suffix = Fabricate(:email_domain_block, domain: 'example.test', allow_with_approval: true)
      full = Fabricate(:email_domain_block, domain: 'mail.example.test', allow_with_approval: true)
      unrelated = Fabricate(:email_domain_block, domain: 'unrelated.example.test')

      expect do
        expect(described_class.requires_approval?('unrelated.example.test', attempt_ip: '192.0.2.2')).to be true
        expect(described_class.requires_approval?('mail.example.test', attempt_ip: '192.0.2.3')).to be true
      end.to change { suffix.history.get(Date.current).accounts }.by(2)
        .and change { full.history.get(Date.current).accounts }.by(1)
        .and not_change { unrelated.history.get(Date.current).accounts }
    end

    context 'with a matching block not requiring approval' do
      before { Fabricate :email_domain_block, domain: input, allow_with_approval: false }

      let(:input) { 'host.example' }

      it { is_expected.to be false }
    end
  end

  describe 'domain moderation pages' do
    it 'filters before paging parents, and loads children even when their names do not match' do
      parent = Fabricate(:email_domain_block, domain: 'parent.example')
      child = Fabricate(:email_domain_block, domain: 'child.example', parent: parent)
      Fabricate(:email_domain_block, domain: 'different.example')
      page = EmailDomainBlocks::AdminPage.load(number: 1, domain: 'PARENT')
      expect(page.total_count).to eq(1)
      expect(page.map(&:id)).to eq([parent.id])
      expect(EmailDomainBlockQueries::ByParentId).not_to receive(:call)
      expect(page.first.children.map(&:id)).to eq([child.id])
    end
  end
end
