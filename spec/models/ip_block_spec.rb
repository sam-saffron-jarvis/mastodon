# frozen_string_literal: true

require 'rails_helper'

RSpec.describe IpBlock do
  it_behaves_like 'Expireable', nil, remove_expired: -> { described_class.remove_expired(Time.current) }

  it 'lists both covering and contained networks, excluding unrelated addresses' do
    covering = Fabricate(:ip_block, ip: '192.168.0.0/16')
    contained = Fabricate(:ip_block, ip: '192.168.0.1')
    Fabricate(:ip_block, ip: '10.0.0.1')

    page = described_class.admin_network_page(page: 1, overlapping: '192.168.0.0/24')

    expect(page).to have_attributes(total_count: 2, to_a: [covering, contained])
  end

  it 'removes only network blocks in the selected direction', :aggregate_failures do
    covering = Fabricate(:ip_block, ip: '2001:db8::/32')
    contained = Fabricate(:ip_block, ip: '2001:db8::1')
    unrelated = Fabricate(:ip_block, ip: '2001:db9::1')

    expect(described_class.remove_matching_network('2001:db8::/48', covering: false)).to eq(1)
    expect { contained.reload }.to raise_error(Mastodon::Persistence::RecordNotFound)
    expect(covering.reload).to be_persisted
    expect(described_class.remove_matching_network('2001:db8::/48', covering: true)).to eq(1)
    expect { covering.reload }.to raise_error(Mastodon::Persistence::RecordNotFound)
    expect(unrelated.reload).to be_persisted
  end

  it 'preserves network-severity distinctions on the registration path', :aggregate_failures do
    Fabricate(:ip_block, ip: '192.0.2.0/24', severity: :sign_up_block)
    Fabricate(:ip_block, ip: '2001:db8::/32', severity: :sign_up_requires_approval)
    Fabricate(:ip_block, ip: '198.51.100.0/24', severity: :no_access)

    expect(described_class.blocks_registration?('192.0.2.1')).to be(true)
    expect(described_class.requires_registration_approval?('192.0.2.1')).to be(false)
    expect(described_class.requires_registration_approval?('2001:db8::1')).to be(true)
    expect(described_class.blocks_registration?('198.51.100.1')).to be(false)
  end

  describe 'Validations' do
    subject { Fabricate.build :ip_block }

    it { is_expected.to validate_presence_of(:ip, :severity) }

    it 'rejects the same network without rejecting a distinct prefix' do
      stored = Fabricate(:ip_block, ip: '192.0.2.5')
      equivalent = Fabricate.build(:ip_block, ip: '192.0.2.5/32')
      parent_network = Fabricate.build(:ip_block, ip: '192.0.2.0/24')

      expect(stored.reload).to be_valid
      expect(equivalent).to be_invalid
      expect(equivalent.errors.added?(:ip, :taken)).to be true
      expect(parent_network).to be_valid
    end

    it { is_expected.to allow_values(:sign_up_requires_approval, :sign_up_block, :no_access).for(:severity) }
  end

  describe '#to_log_human_identifier' do
    let(:ip_block) { described_class.new(ip: '192.168.0.1') }

    it 'combines the IP and prefix into a string' do
      result = ip_block.to_log_human_identifier

      expect(result).to eq('192.168.0.1/32')
    end
  end

  describe '#to_cidr' do
    subject { Fabricate.build(:ip_block, ip:).to_cidr }

    context 'with an IP and a specified prefix' do
      let(:ip) { '192.168.1.0/24' }

      it { is_expected.to eq('192.168.1.0/24') }
    end

    context 'with an IP and a default prefix' do
      let(:ip) { '192.168.1.0' }

      it { is_expected.to eq('192.168.1.0/32') }
    end
  end

  describe '.blocked?' do
    it 'matches IPv4 and IPv6 subnets without including signup-only blocks', :aggregate_failures do
      Fabricate(:ip_block, ip: '192.0.2.0/24', severity: :no_access)
      Fabricate(:ip_block, ip: '2001:db8::/32', severity: :no_access, expires_at: 1.day.ago)
      Fabricate(:ip_block, ip: '198.51.100.0/24', severity: :sign_up_block)

      expect(described_class.blocked?('192.0.2.231')).to be true
      expect(described_class.blocked?('2001:db8::123')).to be true
      expect(described_class.blocked?('198.51.100.231')).to be false
      expect(described_class.blocked?('2001:db9::123')).to be false
    end

    it 'only reads networks on a cache miss and reflects committed changes', :aggregate_failures do
      block = Fabricate(:ip_block, ip: '192.0.2.0/24', severity: :no_access)

      cold = capture_notifications('sql.qsql.ip_blocklist') { expect(described_class.blocked?('192.0.2.31')).to be true }
      warm = capture_notifications('sql.qsql.ip_blocklist') { expect(described_class.blocked?('192.0.2.31')).to be true }
      block.update!(severity: :sign_up_block)
      changed = capture_notifications('sql.qsql.ip_blocklist') { expect(described_class.blocked?('192.0.2.31')).to be false }

      expect(cold.map { |event| event.payload[:label] }).to eq(['IpBlockQueries::Networks'])
      expect(warm).to be_empty
      expect(changed.map { |event| event.payload[:label] }).to eq(['IpBlockQueries::Networks'])
    end

    context 'when the IP is blocked' do
      it 'returns true' do
        described_class.create!(ip: '127.0.0.1', severity: :no_access)

        expect(described_class.blocked?('127.0.0.1')).to be true
      end
    end

    context 'when the IP is not blocked' do
      it 'returns false' do
        expect(described_class.blocked?('127.0.0.1')).to be false
      end
    end
  end

  describe 'after_commit' do
    it 'resets the cache' do
      allow(Rails.cache).to receive(:delete)

      described_class.create!(ip: '127.0.0.1', severity: :no_access)

      expect(Rails.cache).to have_received(:delete).with(described_class::CACHE_KEY)
    end
  end
end
