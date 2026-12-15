require 'model'
require 'diagram'
require 'sysml2/helpers'
require 'sysml2/sysml2_type'
require 'sysml2/sysml2_instances'

# A UML package written as a SysML v2 package. Every package is written to its own file as a root package, in
# folders that follow the package hierarchy, and every element is referenced by the name of its package
# (Components::Component, ComponentTypes::Axis).
class SysML2Model < Model
  include SysML2Helpers

  def self.type_class
    SysML2Type
  end

  def self.diagram_class
    Diagram
  end

  @@unwritten_models = Set.new

  def self.unwritten_models=(models)
    @@unwritten_models = models
  end

  def top?
    @parent.nil?
  end

  def generated?
    return @generated if defined? @generated

    @generated = !top? && !@@unwritten_models.include?(@name) && (@parent.top? || @parent.generated?)
  end

  def ref_name
    identifier_for(@name)
  end

  # Every package is written to its own file as a root package, since a SysML v2 package cannot be continued in
  # another file. Root packages share one namespace, so each gets a unique name: its identifier, with Package
  # appended when that would collide with another package, or with the name of a type or feature, which would hide
  # the package in qualified names (package Sensor and part def Sensor become SensorPackage and Sensor).
  def self.assign_package_names(models)
    taken = Set.new
    reserved = Set.new(SysML2Type.types.select(&:generated?).flat_map { |t| [t.ref_name, *t.features.map(&:name)] })
    models.each do |m|
      name = m.ref_name
      name = "#{name}Package" if taken.include?(name) or reserved.include?(name)
      base, i = name, 1
      name = "#{base}#{i += 1}" while taken.include?(name) or reserved.include?(name)
      taken << name
      m.package_name = name
    end
  end

  attr_accessor :package_name

  def qname
    @package_name
  end

  # The file of the package, relative to the output directory: sub-packages go in a folder named after the parent
  def relative_path
    if @parent.top?
      "#{ref_name}.sysml"
    else
      File.join(@parent.relative_path.delete_suffix('.sysml'), "#{ref_name}.sysml")
    end
  end

  def definitions
    @types.select(&:generated?)
  end

  def instances
    @types.select { |t| t.kind == :instance }
  end

  def content?
    !definitions.empty? or !instances.empty? or @children.any?(&:content?)
  end

  def instance_writer
    @instance_writer ||= instances.empty? ? nil : SysML2Instances.new(self, instances).tap(&:register)
  end

  def all_models
    [self, *@children.flat_map(&:all_models)]
  end

  def write(w)
    w.line "// #{@name}" if @name != @package_name
    w.line "// sub-package of #{@parent.package_name} (#{@parent.relative_path})" unless @parent.top?
    w.block("package #{@package_name}") do
      metadata_annotations(w)
      write_documentation(w, @documentation)
      definitions.each { |t| t.write(w) }
      instance_writer&.write(w)
      @children.select(&:content?).each do |c|
        w.line "// sub-package #{c.package_name}: #{c.relative_path}"
      end
    end
  end

  def metadata_annotations(w)
    SysML2Type.metadata_annotations(w, @stereotypes)
  end

  def self.write_header(w, note = nil)
    w.line "// MTConnect SysML v2 model, version #{$mtconnect_version}"
    w.line '// Generated from the MTConnect SysML XMI by mtconnect_sysml_portal/Format/src/generate_sysml2.rb'
    w.line "// #{note}" if note
    w.line '// Do not edit: changes are overwritten when the model is regenerated.'
    w.line
  end

  def write_file(dir)
    w = Writer.new
    SysML2Model.write_header(w)
    write(w)

    file = File.join(dir, relative_path)
    FileUtils.mkdir_p(File.dirname(file))
    File.write(file, w.to_s)
    $logger.info "Generated #{file} (#{w.lines.length} lines)"
    file
  end

  # Writes every package to one file, for tools that import a single file (Cameo/CATIA Magic). The packages are
  # the same root packages as in the separate files, so the qualified names and the meaning are the same.
  def self.write_bundle(file, models)
    w = Writer.new
    write_header(w, "All #{models.length} packages in one file; the same packages are in sysml2/, one per file.")
    models.each_with_index do |m, i|
      w.line unless i.zero?
      w.line "// ---- #{m.relative_path}"
      m.write(w)
    end
    FileUtils.mkdir_p(File.dirname(file))
    File.write(file, w.to_s)
    $logger.info "Generated #{file} (#{w.lines.length} lines)"
  end
end
