# frozen_string_literal: true

require 'csv'

# Plan an upsert of one CSV into another by a unique key, without calling anything and without deleting anything.
# It is a diff of two files you give it: it knows no CRM and calls no API.
module UpsertPlan
  Table = Struct.new(:name, :headers, :display, :rows, keyword_init: true)

  EMPTY_MODES = %w[keep overwrite].freeze

  # Reads CSV text. Headers are matched trimmed and case-insensitive; a UTF-8 BOM and CRLF line endings are handled.
  # rows keep the raw cells (padded to the header width); values are trimmed only when compared.
  def self.read_table(text, name)
    rows = CSV.parse(text.sub(/\A﻿/, ''), skip_blanks: true)
    raise ArgumentError, "#{name}: no header row" if rows.empty?

    display = rows.shift.map { |h| h.to_s.strip }
    headers = display.map(&:downcase)
    data = rows.map { |r| Array.new(headers.size) { |i| r[i].to_s } }
    Table.new(name: name, headers: headers, display: display, rows: data)
  end

  def self.key_columns(raw)
    cols = raw.to_s.split(',').map { |c| c.strip.downcase }
    raise ArgumentError, '--key needs at least one column name' if cols.empty? || cols.any?(&:empty?)

    cols.uniq
  end

  # Returns [normalised key, display key] for every row; raises on an empty key part or a duplicate key.
  def self.keys_for(table, key_cols)
    idx = key_cols.map { |c| table.headers.index(c) }
    seen = {}
    table.rows.each_with_index.map do |row, i|
      parts = idx.map { |j| row[j].strip }
      if parts.any?(&:empty?)
        raise ArgumentError, "#{table.name} row #{i + 2}: empty key value in column #{key_cols[parts.index(&:empty?)]}"
      end

      norm = parts.map(&:downcase).join('|')
      raise ArgumentError, "duplicate key #{parts.join('|').inspect} in #{table.name} (rows #{seen[norm]} and #{i + 2})" if seen.key?(norm)

      seen[norm] = i + 2
      [norm, parts.join('|')]
    end
  end

  # existing_text / incoming_text: CSV text. key: array of column names (see key_columns). ignore: columns left out of the
  # comparison. empty: 'keep' (an empty incoming cell is not a change) or 'overwrite' (it is, when it differs).
  def self.plan(existing_text, incoming_text, key:, ignore: [], empty: 'keep', existing_name: 'existing file',
                incoming_name: 'incoming file')
    raise ArgumentError, "--empty must be keep or overwrite, got #{empty.inspect}" unless EMPTY_MODES.include?(empty)

    ex = read_table(existing_text, existing_name)
    inc = read_table(incoming_text, incoming_name)
    key_cols = key.map { |c| c.strip.downcase }
    [ex, inc].each do |t|
      missing = key_cols - t.headers
      raise ArgumentError, "key column(s) #{missing.join(', ')} not found in #{t.name}" unless missing.empty?
    end
    raise ArgumentError, "no data rows in #{inc.name}" if inc.rows.empty?

    ex_keys = keys_for(ex, key_cols)
    inc_keys = keys_for(inc, key_cols)
    ignore_cols = ignore.map { |c| c.strip.downcase }
    compared = (ex.headers & inc.headers).uniq - key_cols - ignore_cols
    not_compared = (inc.headers - ex.headers).uniq - ignore_cols
    ex_index = {}
    ex_keys.each_with_index { |(norm, _), i| ex_index[norm] = ex.rows[i] }

    result = { existing_rows: ex.rows.size, incoming_rows: inc.rows.size, key: key_cols, compared: compared,
               not_compared: not_compared, ignored: ignore_cols, empty: empty, inserts: [], updates: [], unchanged: 0,
               incoming_headers: inc.display, plan_rows: [] }
    inc.rows.each_with_index do |row, i|
      norm, shown = inc_keys[i]
      old = ex_index[norm]
      if old.nil?
        result[:inserts] << shown
        result[:plan_rows] << ['insert', row]
        next
      end
      changes = compared.filter_map do |c|
        o = old[ex.headers.index(c)].strip
        n = row[inc.headers.index(c)].strip
        next if o == n
        next if n.empty? && empty == 'keep'

        [inc.display[inc.headers.index(c)], o, n]
      end
      if changes.empty?
        result[:unchanged] += 1
      else
        result[:updates] << { key: shown, changes: changes }
        result[:plan_rows] << ['update', row]
      end
    end
    inc_set = inc_keys.to_h { |norm, _| [norm, true] }
    result[:not_in_incoming] = ex_keys.count { |norm, _| !inc_set.key?(norm) }
    result
  end

  def self.shown(value)
    value.empty? ? '(empty)' : value
  end

  def self.render(r)
    out = +"existing rows: #{r[:existing_rows]}\nincoming rows: #{r[:incoming_rows]}\n"
    out << "key: #{r[:key].join(', ')}\n"
    out << "compared columns: #{r[:compared].empty? ? '(none)' : r[:compared].join(', ')}\n"
    out << "not compared (not in existing): #{r[:not_compared].join(', ')}\n" unless r[:not_compared].empty?
    out << "left out with --ignore: #{r[:ignored].join(', ')}\n" unless r[:ignored].empty?
    out << "empty incoming cells: #{r[:empty] == 'keep' ? 'keep (an empty cell is not a change)' : 'overwrite (an empty cell that differs is a change)'}\n"
    out << "\ninsert: #{r[:inserts].size}\nupdate: #{r[:updates].size}\nunchanged: #{r[:unchanged]}\n"
    out << "not in incoming (nothing is deleted): #{r[:not_in_incoming]}\n"
    out << "\nupdates (#{r[:updates].size})\n"
    r[:updates].each do |u|
      out << "  #{u[:key]}\n"
      u[:changes].each { |c, o, n| out << "    #{c}: #{shown(o)} -> #{shown(n)}\n" }
    end
    out << "\ninserts (#{r[:inserts].size})\n"
    r[:inserts].each { |k| out << "  #{k}\n" }
    out
  end

  # CSV of the incoming rows that are insert or update, with the action as the first column.
  def self.plan_csv(r)
    CSV.generate do |csv|
      csv << (['action'] + r[:incoming_headers])
      r[:plan_rows].each { |action, row| csv << ([action] + row) }
    end
  end

  # Returns { existing:, incoming:, key:, ignore:, empty:, out: }; raises ArgumentError on bad input.
  def self.parse_args(argv)
    args = argv.dup
    opts = { key: nil, ignore: [], empty: 'keep', out: nil }
    files = []
    until args.empty?
      arg = args.shift
      name, inline = arg.start_with?('--') && arg.include?('=') ? arg.split('=', 2) : [arg, nil]
      case name
      when '--key', '--ignore', '--empty', '--out'
        value = inline
        if value.nil?
          raise ArgumentError, "#{name} needs a value" if args.empty?

          value = args.shift
        end
        case name
        when '--key' then opts[:key] = key_columns(value)
        when '--ignore' then opts[:ignore] = value.split(',').map { |c| c.strip.downcase }.reject(&:empty?)
        when '--empty'
          raise ArgumentError, "--empty must be keep or overwrite, got #{value.inspect}" unless EMPTY_MODES.include?(value)

          opts[:empty] = value
        when '--out' then opts[:out] = value
        end
      when /\A-/ then raise ArgumentError, "unknown option #{name}"
      else files << arg
      end
    end
    raise ArgumentError, 'two CSV files are needed: existing.csv incoming.csv' unless files.size == 2
    raise ArgumentError, '--key is required (one column name or a comma list)' unless opts[:key]

    opts.merge(existing: files[0], incoming: files[1])
  end
end
