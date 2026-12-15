require 'set'

# Naming, documentation and text helpers shared by the SysML v2 model, type and instance writers.
module SysML2Helpers
  # SysML v2 reserved words (SysML v2 spec 8.2.2.1.2) and the KerML words the language servers also reject as names
  RESERVED = Set.new(%w{
    about abstract accept action actor after alias all allocate allocation analysis and as assert assign assume at
    attribute bind binding by calc case comment concern connect connection constant constraint crosses decide def
    default defined dependency derived do doc else end entry enum event exhibit exit expose false filter first flow
    for fork frame from hastype if implies import in include individual inout interface istype item join language
    library locale loop merge message meta metadata nonunique not null objective occurrence of or ordered out package
    parallel part perform port private protected public redefines ref references render rendering rep require
    requirement return satisfy send snapshot specializes stakeholder standard state subject subsets succession
    terminate then timeslice to transition true until use variant variation verification verify via view viewpoint
    when while xor namespace subtype
  })

  # MTConnect primitive data types and the SysML v2 scalar value types they specialize
  PRIMITIVE_BASES = {
    'boolean' => 'ScalarValues::Boolean',
    'string' => 'ScalarValues::String',
    'float' => 'ScalarValues::Real',
    'double' => 'ScalarValues::Real',
    'integer' => 'ScalarValues::Integer'
  }

  # UML primitive types referenced by href
  UML_PRIMITIVES = {
    'String' => 'ScalarValues::String',
    'Integer' => 'ScalarValues::Integer',
    'Boolean' => 'ScalarValues::Boolean',
    'Real' => 'ScalarValues::Real',
    'UnlimitedNatural' => 'ScalarValues::Natural'
  }

  INDENT = '    '

  def identifier?(name)
    name.match?(/\A[A-Za-z_][A-Za-z0-9_]*\z/) and !RESERVED.include?(name)
  end

  # The name as written in a declaration: unrestricted names are quoted
  def declared_name(name)
    identifier?(name) ? name.dup : "'#{name.gsub('\\', '\\\\\\\\').gsub("'", "\\\\'")}'"
  end

  # An identifier usable in qualified names. The sysml-v2-lsp does not resolve quoted names after the first
  # segment of a qualified name, so every element whose name is not an identifier also gets this as a short name.
  def identifier_for(name)
    return name.dup if identifier?(name)

    words = name.split(/[^A-Za-z0-9_]+/).reject(&:empty?)
    id = if name.include?(' ') or name.include?(':') or name.include?('/')
           words.map { |w| w[0].upcase + w[1..] }.join
         else
           words.join('_')
         end
    id = "_#{id}" unless id.match?(/\A[A-Za-z_]/)
    id = "#{id}_" if RESERVED.include?(id)
    id
  end

  # `<shortName> 'Declared Name'` or just the name
  def identification(name)
    if identifier?(name)
      name
    else
      "<#{identifier_for(name)}> #{declared_name(name)}"
    end
  end

  def sysml_string(s)
    '"' + s.to_s.gsub('\\', '\\\\\\\\').gsub('"', '\\"').gsub("\n", '\\n') + '"'
  end

  # A comment body. `*/` cannot appear inside a SysML v2 comment.
  def comment_lines(text)
    text.to_s.gsub("\r", '').gsub('*/', '* /').strip.split("\n").map(&:rstrip)
  end

  # Writes `doc /* ... */` (or `doc Name /* ... */`, `comment Name /* ... */`)
  def write_comment(w, keyword, text, name = nil)
    lines = comment_lines(text)
    return if lines.empty?

    head = [keyword, name && declared_name(name)].compact.join(' ')
    if lines.length == 1
      w.line "#{head} /* #{lines.first} */"
    else
      w.line head
      w.line "/* #{lines.first}"
      lines[1..].each { |l| w.line(l.empty? ? ' *' : " * #{l}") }
      w.line ' */'
    end
  end

  # Writes the definition as the element's documentation and every other section (Description, Note, ...) as
  # a documentation comment starting with the section title
  def write_documentation(w, documentation)
    return unless documentation and !documentation.empty?

    sections = documentation.sections.to_a
    definition, others = sections.partition { |s| s.title == 'Definition' }
    definition.each { |s| write_comment(w, 'doc', s.text) }
    # Unnamed: a named doc is a member of its owner and would collide with features of the same name
    others.sort.each { |s| write_comment(w, 'doc', "#{s.title}:\n\n#{s.text.to_s.strip}") }
  end

  def multiplicity(element)
    lower = element.at('./lowerValue')
    upper = element.at('./upperValue')
    return nil if lower.nil? and upper.nil?

    lo = lower ? (lower['value'] || '0') : '1'
    hi = upper ? (upper['value'] || '0') : '1'
    hi = '*' if hi == '-1'
    lo == hi ? "[#{lo}]" : "[#{lo}..#{hi}]"
  end

  # Collects lines with indentation
  class Writer
    attr_reader :lines

    def initialize
      @lines = []
      @depth = 0
    end

    def line(s = '')
      @lines << (s.empty? ? '' : (INDENT * @depth) + s)
    end

    def block(head)
      line "#{head} {"
      @depth += 1
      yield
      @depth -= 1
      line '}'
    end

    # Writes `head;` when the block has no content, `head { ... }` otherwise
    def optional_block(head)
      mark = @lines.length
      @depth += 1
      yield
      @depth -= 1
      if @lines.length == mark
        line "#{head};"
      else
        @lines.insert(mark, (INDENT * @depth) + "#{head} {")
        line '}'
      end
    end

    def to_s
      @lines.join("\n") + "\n"
    end
  end
end
