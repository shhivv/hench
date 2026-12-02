// Generated from this Mac's scripting dictionaries. Embedded as strings because the test target
// declares no resources, and loose files there make SwiftPM warn on every build.

enum SdefFixtures {
    /// TextEdit, as /usr/bin/sdef and OSACopyScriptingDefinitionFromURL translate its .scriptSuite (macOS 27.2).
    static let textEdit = ##"""
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE dictionary SYSTEM "file://localhost/System/Library/DTDs/sdef.dtd">
<dictionary><suite name="Standard Suite" code="????" description="Common classes and commands for most applications."><command name="close" code="coreclos" description="Close an object."><direct-parameter type="specifier" description="the object for the command"/><parameter name="saving" code="savo" type="savo" optional="yes" description="Specifies whether changes should be saved before closing."/><parameter name="saving in" code="kfil" type="alias" optional="yes" description="The file in which to save the object."/></command><command name="count" code="corecnte" description="Return the number of elements of a particular class within an object."><direct-parameter type="specifier" description="the object for the command"/><parameter name="each" code="kocl" type="type" optional="yes" description="The class of objects to be counted."/><result type="integer"/></command><command name="delete" code="coredelo" description="Delete an object."><direct-parameter type="specifier" description="the object for the command"/></command><command name="duplicate" code="coreclon" description="Copy object(s) and put the copies at a new location."><direct-parameter type="specifier" description="the object for the command"/><parameter name="to" code="insh" type="location specifier" optional="yes" description="The location for the new object(s)."/><parameter name="with properties" code="prdt" type="record" optional="yes" description="Properties to be set in the new duplicated object(s)."/></command><command name="exists" code="coredoex" description="Verify if an object exists."><direct-parameter type="specifier" description="the object for the command"/><result type="boolean"/></command><command name="get" code="coregetd" description="Get the data for an object."><direct-parameter type="specifier" description="the object for the command"/><result type="any"/></command><command name="make" code="corecrel" description="Make a new object."><parameter name="new" code="kocl" type="type" description="The class of the new object."/><parameter name="at" code="insh" type="location specifier" optional="yes" description="The location at which to insert the object."/><parameter name="with data" code="data" type="any" optional="yes" description="The initial data for the object."/><parameter name="with properties" code="prdt" type="record" optional="yes" description="The initial values for properties of the object."/><result type="specifier"/></command><command name="move" code="coremove" description="Move object(s) to a new location."><direct-parameter type="specifier" description="the object for the command"/><parameter name="to" code="insh" type="location specifier" description="The new location for the object(s)."/></command><command name="open" code="aevtodoc" description="Open an object."><direct-parameter type="alias" description="The file(s) to be opened."/><result type="document"/></command><command name="print" code="aevtpdoc" description="Print an object."><direct-parameter type="alias" description="The file(s) or document(s) to be printed."/><parameter name="print dialog" code="pdlg" type="boolean" optional="yes" description="Should the application show the Print dialog?"/><parameter name="with properties" code="prdt" type="print settings" optional="yes" description="the print settings"/></command><command name="quit" code="aevtquit" description="Quit an application."><parameter name="saving" code="savo" type="savo" optional="yes" description="Specifies whether changes should be saved before quitting."/></command><command name="save" code="coresave" description="Save an object."><direct-parameter type="specifier" description="the object for the command"/><parameter name="as" code="fltp" type="text" optional="yes" description="The file type in which to save the data."/><parameter name="in" code="kfil" type="alias" optional="yes" description="The file in which to save the object."/></command><command name="set" code="coresetd" description="Set an object&apos;s data."><direct-parameter type="specifier" description="the object for the command"/><parameter name="to" code="data" type="any" description="The new value."/></command><class name="application" code="capp" description="An application&apos;s top level scripting object." inherits="item" plural="applications"><element type="document"/><element type="window"/><property name="frontmost" code="pisf" type="boolean" access="r" description="Is this the frontmost (active) application?"/><property name="name" code="pnam" type="text" access="r" description="The name of the application."/><property name="version" code="vers" type="text" access="r" description="The version of the application."/></class><class name="color" code="colr" description="A color." inherits="item" plural="colors"/><class name="document" code="docu" description="A document." inherits="item" plural="documents"><property name="modified" code="imod" type="boolean" access="r" description="Has the document been modified since the last save?"/><property name="name" code="pnam" type="text" description="The document&apos;s name."/><property name="path" code="ppth" type="text" description="The document&apos;s path."/></class><class name="item" code="cobj" description="A scriptable object." plural="items"><property name="class" code="pcls" type="type" access="r" description="The class of the object."/><property name="properties" code="pALL" type="record" description="All of the object&apos;s properties."/></class><class name="window" code="cwin" description="A window." inherits="item" plural="windows"><property name="bounds" code="pbnd" type="rectangle" description="The bounding rectangle of the window."/><property name="closeable" code="hclb" type="boolean" access="r" description="Whether the window has a close box."/><property name="document" code="docu" type="document" access="r" description="The document whose contents are being displayed in the window."/><property name="floating" code="isfl" type="boolean" access="r" description="Whether the window floats."/><property name="id" code="ID  " type="integer" access="r" description="The unique identifier of the window."/><property name="index" code="pidx" type="integer" description="The index of the window, ordered front to back."/><property name="miniaturizable" code="ismn" type="boolean" access="r" description="Whether the window can be miniaturized."/><property name="miniaturized" code="pmnd" type="boolean" description="Whether the window is currently miniaturized."/><property name="modal" code="pmod" type="boolean" access="r" description="Whether the window is the application&apos;s current modal window."/><property name="name" code="pnam" type="text" description="The full title of the window."/><property name="resizable" code="prsz" type="boolean" access="r" description="Whether the window can be resized."/><property name="titled" code="ptit" type="boolean" access="r" description="Whether the window has a title bar."/><property name="visible" code="pvis" type="boolean" description="Whether the window is currently visible."/><property name="zoomable" code="iszm" type="boolean" access="r" description="Whether the window can be zoomed."/><property name="zoomed" code="pzum" type="boolean" description="Whether the window is currently zoomed."/></class><enumeration name="savo" code="savo"><enumerator name="ask" code="ask " description="Ask the user whether or not to save the file."/><enumerator name="no" code="no  " description="Do not save the file."/><enumerator name="yes" code="yes " description="Save the file."/></enumeration></suite><suite name="Text Suite" code="????" description="A set of basic classes for text processing."><class name="attachment" code="atts" description="Represents an inline text attachment.  This class is used mainly for make commands." inherits="text.ctxt"><property name="file name" code="atfn" type="text" description="The path to the file for the attachment"/></class><class name="attribute run" code="catr" description="This subdivides the text into chunks that all have the same attributes." inherits="item" plural="attribute runs"><element type="attachment"/><element type="attribute run"/><element type="character"/><element type="paragraph"/><element type="word"/><property name="color" code="colr" type="color" description="The color of the first character."/><property name="font" code="font" type="text" description="The name of the font of the first character."/><property name="size" code="ptsz" type="integer" description="The size in points of the first character."/></class><class name="character" code="cha " description="This subdivides the text into characters." inherits="item" plural="characters"><element type="attachment"/><element type="attribute run"/><element type="character"/><element type="paragraph"/><element type="word"/><property name="color" code="colr" type="color" description="The color of the first character."/><property name="font" code="font" type="text" description="The name of the font of the first character."/><property name="size" code="ptsz" type="integer" description="The size in points of the first character."/></class><class name="paragraph" code="cpar" description="This subdivides the text into paragraphs." inherits="item" plural="paragraphs"><element type="attachment"/><element type="attribute run"/><element type="character"/><element type="paragraph"/><element type="word"/><property name="color" code="colr" type="color" description="The color of the first character."/><property name="font" code="font" type="text" description="The name of the font of the first character."/><property name="size" code="ptsz" type="integer" description="The size in points of the first character."/></class><class name="text" code="ctxt" description="Rich (styled) text" id="text.ctxt" inherits="item"><element type="attachment"/><element type="attribute run"/><element type="character"/><element type="paragraph"/><element type="word"/><property name="color" code="colr" type="color" description="The color of the first character."/><property name="font" code="font" type="text" description="The name of the font of the first character."/><property name="size" code="ptsz" type="integer" description="The size in points of the first character."/></class><class name="word" code="cwor" description="This subdivides the text into words." inherits="item" plural="words"><element type="attachment"/><element type="attribute run"/><element type="character"/><element type="paragraph"/><element type="word"/><property name="color" code="colr" type="color" description="The color of the first character."/><property name="font" code="font" type="text" description="The name of the font of the first character."/><property name="size" code="ptsz" type="integer" description="The size in points of the first character."/></class></suite><suite name="TextEdit suite" code="txdt" description="TextEdit specific classes."><class-extension extends="application" description="TextEdit&apos;s top level scripting object."><element type="document"/></class-extension><class-extension extends="document" description="A TextEdit document."><property name="text" code="ctxt" type="text.ctxt" description="The text of the document."/></class-extension></suite><suite name="Type Definitions" code="tpdf" description="Records used in scripting TextEdit"><class name="print settings" code="pset"><property name="copies" code="lwcp" type="integer" description="the number of copies of a document to be printed"/><property name="collating" code="lwcl" type="boolean" description="Should printed copies be collated?"/><property name="starting page" code="lwfp" type="integer" description="the first page of the document to be printed"/><property name="ending page" code="lwlp" type="integer" description="the last page of the document to be printed"/><property name="pages across" code="lwla" type="integer" description="number of logical pages laid across a physical page"/><property name="pages down" code="lwld" type="integer" description="number of logical pages laid out down a physical page"/><property name="requested print time" code="lwqt" type="date" description="the time at which the desktop printer should print the document"/><property name="error handling" code="lweh" type="enum" description="how errors are handled"/><property name="fax number" code="faxn" type="text" description="for fax number"/><property name="target printer" code="trpr" type="text" description="for target printer"/></class><enumeration name="enum" code="enum"><enumerator name="standard" code="lwst" description="Standard PostScript error handling"/><enumerator name="detailed" code="lwdt" description="print a detailed report of PostScript errors"/></enumeration></suite><suite name="Type Names" code="tpnm" description="Other classes and commands" hidden="yes"/></dictionary>
"""##

    /// Finder.app/Contents/Resources/Finder.sdef (macOS 27.2).
    static let finder = ##"""
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE dictionary SYSTEM "file://localhost/System/Library/DTDs/sdef.dtd">

<dictionary>
	<suite name="Standard Suite" code="CoRe" description="Common terms that most applications should support">
		<command name="open" code="aevtodoc" description="Open the specified object(s)">
			<direct-parameter type="specifier" description="list of objects to open"/>
			<parameter name="using" code="usin" type="specifier" optional="yes" description="the application file to open the object with"/>
			<parameter name="with properties" code="prdt" type="record" optional="yes" description="the initial values for the properties, to be included with the open command sent to the application that opens the direct object"/>
		</command>
		<command name="print" code="aevtpdoc" description="Print the specified object(s)">
			<direct-parameter type="specifier" description="list of objects to print"/>
			<parameter name="with properties" code="prdt" type="record" optional="yes" description="optional properties to be included with the print command sent to the application that prints the direct object"/>
		</command>
		<command name="quit" code="aevtquit" description="Quit the Finder"/>
		<command name="activate" code="miscactv" description="Activate the specified window (or the Finder)">
			<direct-parameter type="specifier" optional="yes" description="the window to activate (if not specified, activates the Finder)"/>
		</command>
		<command name="close" code="coreclos" description="Close an object">
			<direct-parameter type="specifier" description="the object to close"/>
		</command>
		<command name="count" code="corecnte" description="Return the number of elements of a particular class within an object">
			<direct-parameter type="specifier" description="the object whose elements are to be counted"/>
			<parameter name="each" code="kocl" type="type" description="the class of the elements to be counted"/>
			<result type="integer" description="the number of elements"/>
		</command>
		<command name="data size" code="coredsiz" description="Return the size in bytes of an object">
			<direct-parameter type="specifier" description="the object whose data size is to be returned"/>
			<parameter name="as" code="rtyp" type="type" optional="yes" description="the data type for which the size is calculated"/>
			<result type="integer" description="the size of the object in bytes"/>
		</command>
		<command name="delete" code="coredelo" description="Move an item from its container to the trash">
			<direct-parameter type="specifier" description="the item to delete"/>
			<result type="specifier" description="to the item that was just deleted"/>
		</command>
		<command name="duplicate" code="coreclon" description="Duplicate one or more object(s)">
			<direct-parameter type="specifier" description="the object(s) to duplicate"/>
			<parameter name="to" code="insh" type="location specifier" optional="yes" description="the new location for the object(s)"/>
			<parameter name="replacing" code="alrp" type="boolean" optional="yes" description="Specifies whether or not to replace items in the destination that have the same name as items being duplicated"/>
			<parameter name="routing suppressed" code="rout" type="boolean" optional="yes" description="Specifies whether or not to autoroute items (default is false). Only applies when copying to the system folder."/>
			<parameter name="exact copy" code="exct" type="boolean" optional="yes" description="Specifies whether or not to copy permissions/ownership as is"/>
			<result type="specifier" description="to the duplicated object(s)"/>
		</command>
		<command name="exists" code="coredoex" description="Verify if an object exists">
			<direct-parameter type="specifier" description="the object in question"/>
			<result type="boolean" description="true if it exists, false if not"/>
		</command>
		<command name="make" code="corecrel" description="Make a new element">
			<parameter name="new" code="kocl" type="type" description="the class of the new element"/>
			<parameter name="at" code="insh" type="location specifier" description="the location at which to insert the element"/>
			<parameter name="to" code="to  " type="specifier" optional="yes" description="when creating an alias file, the original item to create an alias to or when creating a file viewer window, the target of the window"/>
			<parameter name="with properties" code="prdt" type="record" optional="yes" description="the initial values for the properties of the element"/>
			<result type="specifier" description="to the new object(s)"/>
		</command>
		<command name="move" code="coremove" description="Move object(s) to a new location">
			<direct-parameter type="specifier" description="the object(s) to move"/>
			<parameter name="to" code="insh" type="location specifier" description="the new location for the object(s)"/>
			<parameter name="replacing" code="alrp" type="boolean" optional="yes" description="Specifies whether or not to replace items in the destination that have the same name as items being moved"/>
			<parameter name="positioned at" code="mvpl" type="list" optional="yes" description="Gives a list (in local window coordinates) of positions for the destination items"/>
			<parameter name="routing suppressed" code="rout" type="boolean" optional="yes" description="Specifies whether or not to autoroute items (default is false). Only applies when moving to the system folder."/>
			<result type="specifier" description="to the object(s) after they have been moved"/>
		</command>
		<command name="select" code="miscslct" description="Select the specified object(s)">
			<direct-parameter type="specifier" description="the object to select"/>
		</command>
	</suite>

	<suite name="Finder Basics" code="fndr" description="Commonly-used Finder commands and object classes">

		<command name="openVirtualLocation" hidden="yes" code="fndrovir" description="Private event to open a virtual location">
			<access-group identifier="com.apple.private.siri"/>
			<direct-parameter type="text" description="the location to open">
				<access-group identifier="com.apple.private.siri"/>
			</direct-parameter>
		</command>
		<command name="copy" code="misccopy" description="(NOT AVAILABLE YET) Copy the selected items to the clipboard (the Finder must be the front application)"/>
		<command name="sort" code="DATASORT" description="Return the specified object(s) in a sorted list">
			<direct-parameter type="specifier" description="a list of finder objects to sort"/>
			<parameter name="by" code="by  " type="property" description="the property to sort the items by (name, index, date, etc.)"/>
			<result type="specifier" optional="yes" description="the sorted items in their new order"/>
		</command>
		<class name="application" code="capp" description="The Finder">
			<element type="item"/>
			<element type="container"/>
			<element type="disk"/>
			<element type="folder"/>
			<element type="file"/>
			<element type="alias file"/>
			<element type="application file"/>
			<element type="document file"/>
			<element type="internet location file"/>
			<element type="clipping"/>
			<element type="package"/>
			<element type="window"/>
			<element type="Finder window"/>
			<element type="clipping window"/>
			<property name="clipboard" code="pcli" type="specifier" access="r" description="(NOT AVAILABLE YET) the Finder’s clipboard window"/>
			<property name="name" code="pnam" type="text" access="r" description="the Finder’s name"/>
			<property name="visible" code="pvis" type="boolean" description="Is the Finder’s layer visible?"/>
			<property name="frontmost" code="pisf" type="boolean" description="Is the Finder the frontmost process?"/>
			<property name="selection" code="sele" type="specifier" description="the selection in the frontmost Finder window"/>
			<property name="insertion location" code="pins" type="specifier" access="r" description="the container in which a new folder would appear if “New Folder” was selected"/>
			<property name="product version" code="ver2" type="text" access="r" description="the version of the System software running on this computer"/>
			<property name="version" code="vers" type="text" access="r" description="the version of the Finder"/>
			<property name="startup disk" code="sdsk" type="disk" access="r" description="the startup disk"/>
			<property name="desktop" code="desk" type="desktop-object" access="r" description="the desktop"/>
			<property name="trash" code="trsh" type="trash-object" access="r" description="the trash"/>
			<property name="home" code="home" type="folder" access="r" description="the home directory"/>
			<property name="computer container" code="pcmp" type="computer-object" access="r" description="the computer location (as in Go > Computer)"/>
			<property name="Finder preferences" code="pfrp" type="preferences" access="r" description="Various preferences that apply to the Finder as a whole"/>
		</class>
	</suite>

	<suite name="Finder items" code="fndr" description="Commands used with file system items, and basic item definition">
		<command name="clean up" code="fndrfclu" description="Arrange items in window nicely (only applies to open windows in icon view that are not kept arranged)">
			<direct-parameter type="specifier" description="the window to clean up"/>
			<parameter name="by" code="by  " type="property" optional="yes" description="the order in which to clean up the objects (name, index, date, etc.)"/>
		</command>
		<command name="eject" code="fndrejct" description="Eject the specified disk(s)">
			<direct-parameter type="specifier" optional="yes" description="the disk(s) to eject"/>
		</command>
		<command name="empty" code="fndrempt" description="Empty the trash">
			<access-group identifier="com.apple.finder.trash"/>
			<direct-parameter type="specifier" optional="yes" description="“empty” and “empty trash” both do the same thing"/>
			<parameter name="security" code="sec?" type="boolean" optional="yes" description="(obsolete)"/>
		</command>
		<command name="erase" code="fndrfera" description="(NOT AVAILABLE) Erase the specified disk(s)">
			<direct-parameter type="specifier" description="the items to erase"/>
		</command>
		<command name="reveal" code="miscmvis" description="Bring the specified object(s) into view">
			<direct-parameter type="specifier" description="the object to be made visible"/>
		</command>
		<command name="update" code="fndrfupd" description="Update the display of the specified object(s) to match their on-disk representation">
			<direct-parameter type="specifier" description="the item to update"/>
			<parameter name="necessity" code="nec?" type="boolean" optional="yes" description="only update if necessary (i.e. a finder window is open). default is false"/>
			<parameter name="registering applications" code="reg?" type="boolean" optional="yes" description="register applications. default is true"/>
		</command>
		<class name="item" code="cobj" description="An item" plural="items">
			<property name="name" code="pnam" type="text" description="the name of the item"/>
			<property name="displayed name" code="dnam" type="text" access="r" description="the user-visible name of the item"/>
			<property name="name extension" code="nmxt" type="text" description="the name extension of the item (such as “txt”)"/>
			<property name="extension hidden" code="hidx" type="boolean" description="Is the item's extension hidden from the user?"/>
			<property name="index" code="pidx" type="integer" access="r" description="the index in the front-to-back ordering within its container"/>
			<property name="container" code="ctnr" type="specifier" access="r" description="the container of the item"/>
			<property name="disk" code="cdis" type="specifier" access="r" description="the disk on which the item is stored"/>
			<property name="position" code="posn" type="point" description="the position of the item within its parent window (can only be set for an item in a window viewed as icons or buttons)"/>
			<property name="desktop position" code="dpos" type="point" description="the position of the item on the desktop"/>
			<property name="bounds" code="pbnd" type="rectangle" description="the bounding rectangle of the item (can only be set for an item in a window viewed as icons or buttons)"/>
			<property name="label index" code="labi" type="integer" description="the label of the item"/>
			<property name="locked" code="aslk" type="boolean" description="Is the file locked?"/>
			<property name="kind" code="kind" type="text" access="r" description="the kind of the item"/>
			<property name="description" code="dscr" type="text" access="r" description="a description of the item"/>
			<property name="comment" code="comt" type="text" description="the comment of the item, displayed in the “Get Info” window"/>
			<property name="size" code="ptsz" type="double integer" access="r" description="the logical size of the item"/>
			<property name="physical size" code="phys" type="double integer" access="r" description="the actual space used by the item on disk"/>
			<property name="creation date" code="ascd" type="date" access="r" description="the date on which the item was created"/>
			<property name="modification date" code="asmo" type="date" description="the date on which the item was last modified"/>
			<property name="icon" code="iimg" type="icon family" description="the icon bitmap of the item"/>
			<property name="URL" code="pURL" type="text" access="r" description="the URL of the item"/>
			<property name="owner" code="sown" type="text" description="the user that owns the container"/>
			<property name="group" code="sgrp" type="text" description="the user or group that has special access to the container"/>
			<property name="owner privileges" code="ownr" type="priv"/>
			<property name="group privileges" code="gppr" type="priv"/>
			<property name="everyones privileges" code="gstp" type="priv"/>
			<property name="information window" code="iwnd" type="specifier" access="r" description="the information window for the item"/>
			<property name="properties" code="pALL" type="record" description="every property of an item"/>
			<property name="class" code="pcls" type="type" access="r" description="the class of the item"/>
		</class>
		<enumeration name="priv" code="priv">
			<enumerator name="read only" code="read"/>
			<enumerator name="read write" code="rdwr"/>
			<enumerator name="write only" code="writ"/>
			<enumerator name="none" code="none"/>
		</enumeration>
	</suite>

	<suite name="Containers and folders" code="fndr" description="Classes that can contain other file system items">
		<class name="container" code="ctnr" description="An item that contains other items" inherits="item" plural="containers">
			<element type="item"/>
			<element type="container"/>
			<element type="folder"/>
			<element type="file"/>
			<element type="alias file"/>
			<element type="application file"/>
			<element type="document file"/>
			<element type="internet location file"/>
			<element type="clipping"/>
			<element type="package"/>
			<property name="entire contents" code="ects" type="specifier" access="r" description="the entire contents of the container, including the contents of its children"/>
			<property name="expandable" code="pexa" type="boolean" access="r" description="(NOT AVAILABLE YET) Is the container capable of being expanded as an outline?"/>
			<property name="expanded" code="pexp" type="boolean" description="(NOT AVAILABLE YET) Is the container opened as an outline? (can only be set for containers viewed as lists)"/>
			<property name="completely expanded" code="pexc" type="boolean" description="(NOT AVAILABLE YET) Are the container and all of its children opened as outlines? (can only be set for containers viewed as lists)"/>
			<property name="container window" code="cwnd" type="specifier" access="r" description="the container window for this folder"/>
		</class>
		<class name="computer-object" code="ccmp" description="the Computer location (as in Go > Computer)" inherits="item"/>
		<class name="disk" code="cdis" description="A disk" inherits="container" plural="disks">
			<element type="item"/>
			<element type="container"/>
			<element type="folder"/>
			<element type="file"/>
			<element type="alias file"/>
			<element type="application file"/>
			<element type="document file"/>
			<element type="internet location file"/>
			<element type="clipping"/>
			<element type="package"/>
			<property name="id" code="ID  " type="integer" access="r" description="the unique id for this disk (unchanged while disk remains connected and Finder remains running)"/>
			<property name="capacity" code="capa" type="double integer" access="r" description="the total number of bytes (free or used) on the disk"/>
			<property name="free space" code="frsp" type="double integer" access="r" description="the number of free bytes left on the disk"/>
			<property name="ejectable" code="isej" type="boolean" access="r" description="Can the media be ejected (floppies, CDs, and so on)?"/>
			<property name="local volume" code="isrv" type="boolean" access="r" description="Is the media a local volume (as opposed to a file server)?"/>
			<property name="startup" code="istd" type="boolean" access="r" description="Is this disk the boot disk?"/>
			<property name="format" code="dfmt" type="edfm" access="r" description="the filesystem format of this disk"/>
			<property name="journaling enabled" code="Jrnl" type="boolean" access="r" description="Does this disk do file system journaling?"/>
			<property name="ignore privileges" code="igpr" type="boolean" description="Ignore permissions on this disk?"/>
		</class>
		<class name="folder" code="cfol" description="A folder" inherits="container" plural="folders">
			<element type="item"/>
			<element type="container"/>
			<element type="folder"/>
			<element type="file"/>
			<element type="alias file"/>
			<element type="application file"/>
			<element type="document file"/>
			<element type="internet location file"/>
			<element type="clipping"/>
			<element type="package"/>
		</class>
		<class name="desktop-object" code="cdsk" description="Desktop-object is the class of the “desktop” object" inherits="container">
			<element type="item"/>
			<element type="container"/>
			<element type="disk"/>
			<element type="folder"/>
			<element type="file"/>
			<element type="alias file"/>
			<element type="application file"/>
			<element type="document file"/>
			<element type="internet location file"/>
			<element type="clipping"/>
			<element type="package"/>
		</class>
		<class name="trash-object" code="ctrs" description="Trash-object is the class of the “trash” object" inherits="container">
			<element type="item"/>
			<element type="container"/>
			<element type="folder"/>
			<element type="file"/>
			<element type="alias file"/>
			<element type="application file"/>
			<element type="document file"/>
			<element type="internet location file"/>
			<element type="clipping"/>
			<element type="package"/>
			<property name="warns before emptying" code="warn" type="boolean" description="Display a dialog when emptying the trash?"/>
		</class>
		<enumeration name="edfm" code="edfm">
			<enumerator name="Mac OS format" code="dfhf"/>
			<enumerator name="Mac OS Extended format" code="dfh+"/>
			<enumerator name="UFS format" code="dfuf"/>
			<enumerator name="NFS format" code="dfnf"/>
			<enumerator name="audio format" code="dfau"/>
			<enumerator name="ProDOS format" code="dfpr"/>
			<enumerator name="MSDOS format" code="dfms"/>
			<enumerator name="NTFS format" code="dfnt"/>
			<enumerator name="ISO 9660 format" code="df96"/>
			<enumerator name="High Sierra format" code="dfhs"/>
			<enumerator name="QuickTake format" code="dfqt"/>
			<enumerator name="Apple Photo format" code="dfph"/>
			<enumerator name="AppleShare format" code="dfas"/>
			<enumerator name="UDF format" code="dfud"/>
			<enumerator name="WebDAV format" code="dfwd"/>
			<enumerator name="FTP format" code="dfft"/>
			<enumerator name="Packet written UDF format" code="dfpu"/>
			<enumerator name="Xsan format" code="dfac"/>
			<enumerator name="APFS format" code="dfap"/>
			<enumerator name="ExFAT format" code="dfxf"/>
			<enumerator name="SMB format" code="dfsm"/>
			<enumerator name="unknown format" code="df??"/>
		</enumeration>
	</suite>

	<suite name="Files" code="fndr" description="Classes representing files">
		<class name="file" code="file" description="A file" inherits="item" plural="files">
			<property name="file type" code="asty" type="type" description="the OSType identifying the type of data contained in the item"/>
			<property name="creator type" code="fcrt" type="type" description="the OSType identifying the application that created the item"/>
			<property name="stationery" code="pspd" type="boolean" description="Is the file a stationery pad?"/>
			<property name="product version" code="ver2" type="text" access="r" description="the version of the product (visible at the top of the “Get Info” window)"/>
			<property name="version" code="vers" type="text" access="r" description="the version of the file (visible at the bottom of the “Get Info” window)"/>
		</class>
		<class name="alias file" code="alia" description="An alias file (created with “Make Alias”)" inherits="file" plural="alias files">
			<property name="original item" code="orig" type="specifier" description="the original item pointed to by the alias"/>
		</class>
		<class name="application file" code="appf" description="An application's file on disk" inherits="file" plural="application files">
			<property name="id" code="ID  " type="text" access="r" description="the bundle identifier or creator type of the application"/>
			<property name="suggested size" code="sprt" type="integer" access="r" description="(AVAILABLE IN 10.1 TO 10.4) the memory size with which the developer recommends the application be launched"/>
			<property name="minimum size" code="mprt" type="integer" description="(AVAILABLE IN 10.1 TO 10.4) the smallest memory size with which the application can be launched"/>
			<property name="preferred size" code="appt" type="integer" description="(AVAILABLE IN 10.1 TO 10.4) the memory size with which the application will be launched"/>
			<property name="accepts high level events" code="isab" type="boolean" access="r" description="Is the application high-level event aware? (OBSOLETE: always returns true)"/>
			<property name="has scripting terminology" code="hscr" type="boolean" access="r" description="Does the process have a scripting terminology, i.e., can it be scripted?"/>
			<property name="opens in Classic" code="Clsc" type="boolean" description="(AVAILABLE IN 10.1 TO 10.4) Should the application launch in the Classic environment?"/>
		</class>
		<class name="document file" code="docf" description="A document file" inherits="file" plural="document files"/>
		<class name="internet location file" code="inlf" description="A file containing an internet location" inherits="file" plural="internet location files">
			<property name="location" code="iloc" type="text" access="r" description="the internet location"/>
		</class>
		<class name="clipping" code="clpf" description="A clipping" inherits="file" plural="clippings">
			<property name="clipping window" code="lwnd" type="specifier" access="r" description="(NOT AVAILABLE YET) the clipping window for this clipping"/>
		</class>
		<class name="package" code="pack" description="A package" inherits="item" plural="packages"/>
	</suite>

	<suite name="Window classes" code="fndr" description="Classes representing windows">
		<class name="window" code="cwin" description="A window" plural="windows">
			<property name="id" code="ID  " type="integer" access="r" description="the unique id for this window"/>
			<property name="position" code="posn" type="point" description="the upper left position of the window"/>
			<property name="bounds" code="pbnd" type="rectangle" description="the boundary rectangle for the window"/>
			<property name="titled" code="ptit" type="boolean" access="r" description="Does the window have a title bar?"/>
			<property name="name" code="pnam" type="text" access="r" description="the name of the window"/>
			<property name="index" code="pidx" type="integer" description="the number of the window in the front-to-back layer ordering"/>
			<property name="closeable" code="hclb" type="boolean" access="r" description="Does the window have a close box?"/>
			<property name="floating" code="isfl" type="boolean" access="r" description="Does the window have a title bar?"/>
			<property name="modal" code="pmod" type="boolean" access="r" description="Is the window modal?"/>
			<property name="resizable" code="prsz" type="boolean" access="r" description="Is the window resizable?"/>
			<property name="zoomable" code="iszm" type="boolean" access="r" description="Is the window zoomable?"/>
			<property name="zoomed" code="pzum" type="boolean" description="Is the window zoomed?"/>
			<property name="visible" code="pvis" type="boolean" access="r" description="Is the window visible (always true for open Finder windows)?"/>
			<property name="collapsed" code="wshd" type="boolean" description="Is the window collapsed"/>
			<property name="properties" code="pALL" type="record" description="every property of a window"/>
		</class>
		<class name="Finder window" code="brow" description="A file viewer window" inherits="window" plural="Finder windows">
			<property name="target" code="fvtg" type="specifier" description="the container at which this file viewer is targeted"/>
			<property name="current view" code="pvew" type="ecvw" description="the current view for the container window"/>
			<property name="icon view options" code="icop" type="icon view options" access="r" description="the icon view options for the container window"/>
			<property name="list view options" code="lvop" type="list view options" access="r" description="the list view options for the container window"/>
			<property name="column view options" code="cvop" type="column view options" access="r" description="the column view options for the container window"/>
			<property name="toolbar visible" code="tbvi" type="boolean" description="Is the window's toolbar visible?"/>
			<property name="statusbar visible" code="stvi" type="boolean" description="Is the window's status bar visible?"/>
			<property name="pathbar visible" code="pbvi" type="boolean" description="Is the window's path bar visible?"/>
			<property name="sidebar width" code="sbwi" type="integer" description="the width of the sidebar for the container window"/>
		</class>
		<class name="desktop window" code="dktw" description="the desktop window" inherits="Finder window"/>
		<class name="information window" code="iwnd" description="An inspector window (opened by “Show Info”)" inherits="window">
			<property name="item" code="cobj" type="specifier" access="r" description="the item from which this window was opened"/>
			<property name="current panel" code="panl" type="ipnl" description="the current panel in the information window"/>
		</class>
		<class name="preferences window" code="pwnd" description="The Finder Preferences window" inherits="window">
			<property name="current panel" code="panl" type="pple" description="The current panel in the Finder preferences window"/>
		</class>
		<class name="clipping window" code="lwnd" description="The window containing a clipping" inherits="window" plural="clipping windows"/>
		<enumeration name="ipnl" code="ipnl">
			<enumerator name="General Information panel" code="gpnl"/>
			<enumerator name="Sharing panel" code="spnl"/>
			<enumerator name="Memory panel" code="mpnl"/>
			<enumerator name="Preview panel" code="vpnl"/>
			<enumerator name="Application panel" code="apnl"/>
			<enumerator name="Languages panel" code="pklg"/>
			<enumerator name="Plugins panel" code="pkpg"/>
			<enumerator name="Name &amp; Extension panel" code="npnl"/>
			<enumerator name="Comments panel" code="cpnl"/>
			<enumerator name="Content Index panel" code="cinl"/>
			<enumerator name="Burning panel" code="bpnl"/>
			<enumerator name="More Info panel" code="minl"/>
			<enumerator name="Simple Header panel" code="shnl"/>
		</enumeration>
		<enumeration name="pple" code="pple">
			<enumerator name="General Preferences panel" code="pgnp"/>
			<enumerator name="Label Preferences panel" code="plbp"/>
			<enumerator name="Sidebar Preferences panel" code="psid"/>
			<enumerator name="Advanced Preferences panel" code="padv"/>
		</enumeration>
		<enumeration name="ecvw" code="ecvw">
			<enumerator name="icon view" code="icnv"/>
			<enumerator name="list view" code="lsvw"/>
			<enumerator name="column view" code="clvw"/>
			<enumerator name="group view" code="flvw"/>
			<enumerator name="flow view" code="flvw"/>
		</enumeration>
	</suite>

	<suite name="Legacy suite" code="fleg" description="Operations formerly handled by the Finder, but now automatically delegated to other applications">
		<command name="restart" code="fndrrest" description="Restart the computer"/>
		<command name="shut down" code="fndrshut" description="Shut Down the computer"/>
		<command name="sleep" code="fndrslep" description="Put the computer to sleep"/>
		<class-extension extends="application" description="The Finder">
			<property name="desktop picture" code="dpic" type="file" description="the desktop picture of the main monitor"/>
		</class-extension>
		<class name="process" code="prcs" description="A process running on this computer" plural="processes">
			<property name="name" code="pnam" type="text" access="r" description="the name of the process"/>
			<property name="visible" code="pvis" type="boolean" description="Is the process' layer visible?"/>
			<property name="frontmost" code="pisf" type="boolean" description="Is the process the frontmost process?"/>
			<property name="file" code="file" type="specifier" access="r" description="the file from which the process was launched"/>
			<property name="file type" code="asty" type="type" access="r" description="the OSType of the file type of the process"/>
			<property name="creator type" code="fcrt" type="type" access="r" description="the OSType of the creator of the process (the signature)"/>
			<property name="accepts high level events" code="isab" type="boolean" access="r" description="Is the process high-level event aware (accepts open application, open document, print document, and quit)?"/>
			<property name="accepts remote events" code="revt" type="boolean" access="r" description="Does the process accept remote events?"/>
			<property name="has scripting terminology" code="hscr" type="boolean" access="r" description="Does the process have a scripting terminology, i.e., can it be scripted?"/>
			<property name="total partition size" code="appt" type="integer" access="r" description="the size of the partition with which the process was launched"/>
			<property name="partition space used" code="pusd" type="integer" access="r" description="the number of bytes currently used in the process' partition"/>
		</class>
		<class name="application process" code="pcap" description="A process launched from an application file" inherits="process" plural="application processes">
			<property name="application file" code="appf" type="application file" access="r" description="the application file from which this process was launched"/>
		</class>
		<class name="desk accessory process" code="pcda" description="A process launched from a desk accessory file" inherits="process" plural="desk accessory processes">
			<property name="desk accessory file" code="dafi" type="specifier" access="r" description="the desk accessory file from which this process was launched"/>
		</class>
	</suite>

	<suite name="Type Definitions" code="tpdf" description="Definitions of records used in scripting the Finder">
		<class name="preferences" code="cprf" description="The Finder Preferences">
			<property name="window" code="cwin" type="preferences window" access="r" description="the window that would open if Finder preferences was opened"/>
			<property name="icon view options" code="icop" type="icon view options" access="r" description="the default icon view options"/>
			<property name="list view options" code="lvop" type="list view options" access="r" description="the default list view options"/>
			<property name="column view options" code="cvop" type="column view options" access="r" description="the column view options for all windows"/>
			<property name="folders spring open" code="sprg" type="boolean" description="Spring open folders after the specified delay?"/>
			<property name="delay before springing" code="dela" type="real" description="the delay before springing open a container in seconds (from 0.167 to 1.169)"/>
			<property name="desktop shows hard disks" code="pdhd" type="boolean" description="Hard disks appear on the desktop?"/>
			<property name="desktop shows external hard disks" code="pehd" type="boolean" description="External hard disks appear on the desktop?"/>
			<property name="desktop shows removable media" code="pdrm" type="boolean" description="CDs, DVDs, and iPods appear on the desktop?"/>
			<property name="desktop shows connected servers" code="pdsv" type="boolean" description="Connected servers appear on the desktop?"/>
			<property name="new window target" code="pnwt" type="specifier" description="target location for a newly-opened Finder window"/>
			<property name="folders open in new windows" code="ponw" type="boolean" description="Folders open into new windows?"/>
			<property name="folders open in new tabs" code="pont" type="boolean" description="Folders open into new tabs?"/>
			<property name="new windows open in column view" code="pocv" type="boolean" description="Open new windows in column view?"/>
			<property name="all name extensions showing" code="psnx" type="boolean" description="Show name extensions, even for items whose “extension hidden” is true?"/>
		</class>
		<class name="label" code="clbl" description="(NOT AVAILABLE YET) A Finder label (name and color)">
			<property name="name" code="pnam" type="text" description="the name associated with the label"/>
			<property name="index" code="pidx" type="integer" description="the index in the front-to-back ordering within its container"/>
			<property name="color" code="colr" type="RGB color" description="the color associated with the label"/>
		</class>
		<class name="icon family" code="ifam" description="(NOT AVAILABLE YET) A family of icons">
			<property name="large monochrome icon and mask" code="ICN#" type="ICN#" access="r" description="the large black-and-white icon and the mask for large icons"/>
			<property name="large 8 bit mask" code="l8mk" type="l8mk" access="r" description="the large 8-bit mask for large 32-bit icons"/>
			<property name="large 32 bit icon" code="il32" type="il32" access="r" description="the large 32-bit color icon"/>
			<property name="large 8 bit icon" code="icl8" type="icl8" access="r" description="the large 8-bit color icon"/>
			<property name="large 4 bit icon" code="icl4" type="icl4" access="r" description="the large 4-bit color icon"/>
			<property name="small monochrome icon and mask" code="ics#" type="ics#" access="r" description="the small black-and-white icon and the mask for small icons"/>
			<property name="small 8 bit mask" code="ics8" type="s8mk" access="r" description="the small 8-bit mask for small 32-bit icons"/>
			<property name="small 32 bit icon" code="is32" type="is32" access="r" description="the small 32-bit color icon"/>
			<property name="small 8 bit icon" code="ics8" type="ics8" access="r" description="the small 8-bit color icon"/>
			<property name="small 4 bit icon" code="ics4" type="ics4" access="r" description="the small 4-bit color icon"/>
		</class>
		<class name="icon view options" code="icop" description="the icon view options">
			<property name="arrangement" code="iarr" type="earr" description="the property by which to keep icons arranged"/>
			<property name="icon size" code="lvis" type="integer" description="the size of icons displayed in the icon view"/>
			<property name="shows item info" code="mnfo" type="boolean" description="additional info about an item displayed in icon view"/>
			<property name="shows icon preview" code="prvw" type="boolean" description="displays a preview of the item in icon view"/>
			<property name="text size" code="fsiz" type="integer" description="the size of the text displayed in the icon view"/>
			<property name="label position" code="lpos" type="epos" description="the location of the label in reference to the icon"/>
			<property name="background picture" code="ibkg" type="file" description="the background picture of the icon view"/>
			<property name="background color" code="colr" type="RGB color" description="the background color of the icon view"/>
		</class>
		<class name="column view options" code="cvop" description="the column view options">
			<property name="text size" code="fsiz" type="integer" description="the size of the text displayed in the column view"/>
			<property name="shows icon" code="shic" type="boolean" description="displays an icon next to the label in column view"/>
			<property name="shows icon preview" code="prvw" type="boolean" description="displays a preview of the item in column view"/>
			<property name="shows preview column" code="shpr" type="boolean" description="displays the preview column in column view"/>
			<property name="discloses preview pane" code="dspr" type="boolean" description="discloses the preview pane of the preview column in column view"/>
		</class>
		<class name="list view options" code="lvop" description="the list view options">
			<element type="column"/>
			<property name="calculates folder sizes" code="sfsz" type="boolean" description="Are folder sizes calculated and displayed in the window?"/>
			<property name="shows icon preview" code="prvw" type="boolean" description="displays a preview of the item in list view"/>
			<property name="icon size" code="lvis" type="lvic" description="the size of icons displayed in the list view"/>
			<property name="text size" code="fsiz" type="integer" description="the size of the text displayed in the list view"/>
			<property name="sort column" code="srtc" type="column" description="the column that the list view is sorted on"/>
			<property name="uses relative dates" code="urdt" type="boolean" description="Are relative dates (e.g., today, yesterday) shown in the list view?"/>
		</class>
		<class name="column" code="lvcl" description="a column of a list view" plural="columns">
			<property name="index" code="pidx" type="integer" description="the index in the front-to-back ordering within its container"/>
			<property name="name" code="pnam" type="elsv" access="r" description="the column name"/>
			<property name="sort direction" code="sord" type="sodr" description="The direction in which the window is sorted"/>
			<property name="width" code="clwd" type="integer" description="the width of this column"/>
			<property name="minimum width" code="clwn" type="integer" access="r" description="the minimum allowed width of this column"/>
			<property name="maximum width" code="clwm" type="integer" access="r" description="the maximum allowed width of this column"/>
			<property name="visible" code="pvis" type="boolean" description="is this column visible"/>
		</class>
		<class name="alias list" code="alst" description="A list of aliases. Use ‘as alias list’ when a list of aliases is needed (instead of a list of file system item references)."/>
		<enumeration name="earr" code="earr">
			<enumerator name="not arranged" code="narr"/>
			<enumerator name="snap to grid" code="grda"/>
			<enumerator name="arranged by name" code="nama"/>
			<enumerator name="arranged by modification date" code="mdta"/>
			<enumerator name="arranged by creation date" code="cdta"/>
			<enumerator name="arranged by size" code="siza"/>
			<enumerator name="arranged by kind" code="kina"/>
			<enumerator name="arranged by label" code="laba"/>
		</enumeration>
		<enumeration name="epos" code="epos">
			<enumerator name="right" code="lrgt"/>
			<enumerator name="bottom" code="lbot"/>
		</enumeration>
		<enumeration name="sodr" code="sodr">
			<enumerator name="normal" code="snrm"/>
			<enumerator name="reversed" code="srvs"/>
		</enumeration>
		<enumeration name="elsv" code="elsv">
			<enumerator name="name column" code="elsn"/>
			<enumerator name="modification date column" code="elsm"/>
			<enumerator name="creation date column" code="elsc"/>
			<enumerator name="size column" code="elss"/>
			<enumerator name="kind column" code="elsk"/>
			<enumerator name="label column" code="elsl"/>
			<enumerator name="version column" code="elsv"/>
			<enumerator name="comment column" code="elsC"/>
		</enumeration>
		<enumeration name="lvic" code="lvic">
			<enumerator name="small icon" code="smic"/>
			<enumerator name="large icon" code="lgic"/>
		</enumeration>
	</suite>

	<suite name="Enumerations" code="tpnm" description="Enumerations for the Finder" hidden="yes">
		<enumeration name="isiz" code="isiz" hidden="yes">
			<enumerator name="mini" code="miic"/>
			<enumerator name="small" code="smic"/>
			<enumerator name="large" code="lgic"/>
		</enumeration>
		<enumeration name="sort" code="sort" hidden="yes">
			<enumerator name="name" code="pnam"/>
			<enumerator name="modification date" code="asmo"/>
			<enumerator name="creation date" code="ascd"/>
			<enumerator name="size" code="phys"/>
			<enumerator name="kind" code="kind"/>
			<enumerator name="label index" code="labi"/>
			<enumerator name="comment" code="comt"/>
			<enumerator name="version" code="vers"/>
		</enumeration>
		<value-type name="unsigned integer" code="magn"/>
		<value-type name="double integer" code="comp"/>
		<value-type name="RGB color" code="cRGB"/>
		<value-type name="list" code="list"/>
		<value-type name="property" code="prop"/>
		<value-type name="ICN#" code="ICN#"/>
		<value-type name="icl4" code="icl4"/>
		<value-type name="icl8" code="icl8"/>
		<value-type name="ics#" code="ics#"/>
		<value-type name="ics4" code="ics4"/>
		<value-type name="ics8" code="ics8"/>
		<value-type name="il32" code="il32"/>
		<value-type name="is32" code="is32"/>
		<value-type name="l8mk" code="l8mk"/>
		<value-type name="s8mk" code="s8mk"/>
	</suite>

</dictionary>
"""##

    /// Safari.app/Contents/Resources/Safari.sdef (macOS 27.2): includes CocoaStandard.sdef.
    static let safari = ##"""
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE dictionary SYSTEM "file://localhost/System/Library/DTDs/sdef.dtd">

<dictionary xmlns:xi="http://www.w3.org/2003/XInclude">
    <xi:include href="file:///System/Library/ScriptingDefinitions/CocoaStandard.sdef" xpointer="xpointer(/dictionary/suite)"/>

    <suite name="Safari suite" code="sfri" description="Safari specific classes">

        <class-extension extends="window" description="A Safari window.">
            <cocoa class="BrowserWindow"/>
            <property type="tab" name="current tab" code="cTab" description="The current tab.">
                <cocoa key="currentTabViewItem"/>
            </property>
            <element type="tab">
                <cocoa key="orderedTabViewItems"/>
            </element>
        </class-extension>

        <class-extension extends="document" description="A Safari document representing the active tab in a window.">
            <cocoa class="BrowserDocument"/>
            <property type="text" name="source" code="conT" access="r" description="The HTML source of the web page currently loaded in the document.">
                <cocoa key="source"/>
            </property>
            <property type="text" name="URL" code="pURL" description="The current URL of the document.">
                <cocoa key="URLString"/>
            </property>
            <property type="text" name="text" code="ctxt" access="r" description="The text of the web page currently loaded in the document. Modifications to text aren't reflected on the web page.">
                <cocoa key="text"/>
            </property>
            <responds-to command="do JavaScript">
                <cocoa method="handleDoJavaScriptCommand:"/>
            </responds-to>
            <responds-to command="email contents">
                <cocoa method="handleEmailContentsCommand:"/>
            </responds-to>
            <responds-to command="search the web">
                <cocoa method="handleSearchTheWebCommand:"/>
            </responds-to>
        </class-extension>

        <class name="tab" plural="tabs" code="bTab" description="A Safari window tab.">
            <cocoa class="BrowserTabViewItem"/>
            <property type="text" name="source" code="conT" access="r" description="The HTML source of the web page currently loaded in the tab.">
                <cocoa key="source"/>
            </property>
            <property type="text" name="URL" code="pURL" description="The current URL of the tab.">
                <cocoa key="URLString"/>
            </property>
            <property type="number" name="index" code="pidx" access="r" description="The index of the tab, ordered left to right.">
                <cocoa key="orderedIndex"/>
            </property>
            <property type="text" name="text" code="ctxt" access="r" description="The text of the web page currently loaded in the tab. Modifications to text aren't reflected on the web page.">
                <cocoa key="text"/>
            </property>
            <property type="boolean" name="visible" code="pvis" access="r" description="Whether the tab is currently visible.">
                <cocoa key="isVisible"/>
            </property>
            <property type="text" name="name" code="pnam" access="r" description="The name of the tab.">
                <cocoa key="title"/>
            </property>
            <responds-to command="do JavaScript">
                <cocoa method="handleDoJavaScriptCommand:"/>
            </responds-to>
            <responds-to command="email contents">
                <cocoa method="handleEmailContentsCommand:"/>
            </responds-to>
            <responds-to command="close">
                <cocoa method="handleCloseScriptCommand:"/>
            </responds-to>
            <responds-to command="search the web">
                <cocoa method="handleSearchTheWebCommand:"/>
            </responds-to>
            <property type="number" name="pid" code="wpid" access="r" description="The pid of the WebContent process backing the tab, if it exists." hidden="yes">
                <cocoa key="webProcessIdentifier"/>
            </property>
        </class>

        <class code="srcP" name="sourceProvider" hidden="yes">
            <cocoa class="ScriptPageSourceProvider"/>
            <responds-to command="get">
                <cocoa method="handleGetScriptCommand:"/>
            </responds-to>
        </class>

        <class code="txtP" name="contentsProvider" hidden="yes">
            <cocoa class="ScriptPageContentsProvider"/>
            <responds-to command="get">
                <cocoa method="handleGetScriptCommand:"/>
            </responds-to>
        </class>

        <command name="add reading list item" code="sfriarli" description="Add a new Reading List item with the given URL. Allows a custom title and preview text to be specified.">
            <cocoa class="AddReadingListItemCommand"/>
            <direct-parameter type="text" description="URL of the Reading List item"/>
            <parameter type="text" name="and preview text" code="rlip" optional="yes" description="Preview text for the Reading List item, usually the first few sentences of the article">
                <cocoa key="PreviewText"/>
            </parameter>
            <parameter type="text" name="with title" code="rlit" optional="yes" description="Title of the Reading List item">
                <cocoa key="Title"/>
            </parameter>
        </command>

        <command name="do JavaScript" code="sfridojs" description="Applies a string of JavaScript code to a document.">
            <cocoa class="DoJavaScriptCommand"/>
            <direct-parameter type="text" description="The JavaScript code to evaluate."/>
            <parameter name="in" code="dcnm" optional="yes" description="The tab that the JavaScript should be evaluated in.">
                <cocoa key="Target"/>
                <type type="document"/>
                <type type="tab"/>
            </parameter>
            <result type="any"/>
        </command>

        <command name="email contents" code="sfrimlct" description="Emails the contents of a tab.">
            <cocoa class="EmailContents"/>
            <parameter name="of" code="dcnm" optional="yes" description="The tab to send.">
                <cocoa key="Target"/>
                <type type="tab"/>
                <type type="document"/>
            </parameter>
        </command>

        <command name="search the web" code="sfrisrch" description="Searches the web using Safari's current search provider.">
            <cocoa class="SearchTheWeb"/>
            <parameter name="in" code="dcnm" optional="yes" description="The tab that the search results should shown in.">
                <cocoa key="Target"/>
                <type type="document"/>
                <type type="tab"/>
            </parameter>
            <parameter type="text" name="for" code="qury" description="The query to search for.">
                <cocoa key="Query"/>
            </parameter>
        </command>

        <command name="show bookmarks" code="sfriopbk" description="Shows Safari's bookmarks.">
            <cocoa class="ShowBookmarks"/>
        </command>

        <command name="show extensions preferences" code="sfrissep" hidden="yes" description="Show Safari Extensions preferences.">
            <cocoa class="ShowExtensionsPreferences"/>
            <access-group identifier="com.apple.Safari.show-extensions-preferences"/>
            <direct-parameter type="text" description="The identifier of the extension to select."/>
        </command>

        <command name="dispatch message to extension" code="sfridste" hidden="yes" description="Dispatch a message to a Safari Extension.">
            <cocoa class="DispatchMessageToExtension"/>
            <access-group identifier="com.apple.Safari.dispatch-message-to-extension"/>
            <direct-parameter type="any" description="A dictionary describing the message"/>
        </command>

        <command name="sync all plist to disk" code="sfriplst" hidden="yes" description="Make sure that all in-memory structures are in-sync with their on-disk counterparts.">
            <access-group identifier="com.apple.private.Safari.sync-plist"/>
        </command>

        <command name="show privacy report" code="sfripvrp" hidden="yes" description="Show Safari's Privacy Report">
            <cocoa class="ShowPrivacyReport"/>
        </command>

        <command name="show credit card settings" code="sfrisccs" hidden="yes" description="Show Safari Credit Card Settings.">
            <cocoa class="ShowCreditCardSettings"/>
        </command>

    </suite>
</dictionary>
"""##

    /// /System/Library/ScriptingDefinitions/CocoaStandard.sdef (macOS 27.2).
    static let cocoaStandard = ##"""
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE dictionary SYSTEM "file://localhost/System/Library/DTDs/sdef.dtd">

<dictionary title="Standard Terminology">

	<suite name="Standard Suite" code="????" description="Common classes and commands for all applications.">

		<command name="open" code="aevtodoc" description="Open a document.">
			<direct-parameter description="The file(s) to be opened.">
				<type type="file"/>
				<type type="file" list="yes"/>
			</direct-parameter>
			<result description="The opened document(s).">
				<type type="document"/>
				<type type="document" list="yes"/>
			</result>
		</command>

		<enumeration name="save options" code="savo">
			<enumerator name="yes" code="yes " description="Save the file."/>
			<enumerator name="no" code="no  " description="Do not save the file."/>
			<enumerator name="ask" code="ask " description="Ask the user whether or not to save the file."/>
		</enumeration>

		<command name="close" code="coreclos" description="Close a document.">
			<cocoa class="NSCloseCommand"/>
			<access-group identifier="*"/>
			<direct-parameter type="specifier" requires-access="r" description="the document(s) or window(s) to close."/>
			<parameter name="saving" code="savo" type="save options" optional="yes" description="Should changes be saved before closing?">
				<cocoa key="SaveOptions"/>
			</parameter>
			<parameter name="saving in" code="kfil" type="file" optional="yes" description="The file in which to save the document, if so.">
				<cocoa key="File"/>
			</parameter>
		</command>

		<command name="save" code="coresave" description="Save a document.">
			<access-group identifier="*"/>
			<direct-parameter type="specifier" requires-access="r" description="The document(s) or window(s) to save."/>
			<parameter name="in" code="kfil" type="file" optional="yes" description="The file in which to save the document.">
				<cocoa key="File"/>
			</parameter>
			<parameter name="as" code="fltp" type="saveable file format" optional="yes" description="The file format to use.">
				<cocoa key="FileType"/>
			</parameter>
		</command>

		<enumeration name="printing error handling" code="enum">
			<enumerator name="standard" code="lwst" description="Standard PostScript error handling">
				<cocoa boolean-value="NO"/>
			</enumerator>
			<enumerator name="detailed" code="lwdt" description="print a detailed report of PostScript errors">
				<cocoa boolean-value="YES"/>
			</enumerator>
		</enumeration>

		<record-type name="print settings" code="pset">
			<property name="copies" code="lwcp" type="integer" description="the number of copies of a document to be printed">
				<cocoa key="NSCopies"/>
			</property>
			<property name="collating" code="lwcl" type="boolean" description="Should printed copies be collated?">
				<cocoa key="NSMustCollate"/>
			</property>
			<property name="starting page" code="lwfp" type="integer" description="the first page of the document to be printed">
				<cocoa key="NSFirstPage"/>
			</property>
			<property name="ending page" code="lwlp" type="integer" description="the last page of the document to be printed">
				<cocoa key="NSLastPage"/>
			</property>
			<property name="pages across" code="lwla" type="integer" description="number of logical pages laid across a physical page">
				<cocoa key="NSPagesAcross"/>
			</property>
			<property name="pages down" code="lwld" type="integer" description="number of logical pages laid out down a physical page">
				<cocoa key="NSPagesDown"/>
			</property>
			<property name="requested print time" code="lwqt" type="date" description="the time at which the desktop printer should print the document">
				<cocoa key="NSPrintTime"/>
			</property>
			<property name="error handling" code="lweh" type="printing error handling" description="how errors are handled">
				<cocoa key="NSDetailedErrorReporting"/>
			</property>
			<property name="fax number" code="faxn" type="text" description="for fax number">
				<cocoa key="NSFaxNumber"/>
			</property>
			<property name="target printer" code="trpr" type="text" description="for target printer">
				<cocoa key="NSPrinterName"/>
			</property>
		</record-type>

		<command name="print" code="aevtpdoc" description="Print a document.">
			<direct-parameter description="The file(s), document(s), or window(s) to be printed.">
				<type type="file" list="yes"/>
				<type type="specifier"/>
			</direct-parameter>
			<parameter name="with properties" code="prdt" type="print settings" optional="yes" description="The print settings to use.">
				<cocoa key="PrintSettings"/>
			</parameter>
			<parameter name="print dialog" code="pdlg" type="boolean" optional="yes" description="Should the application show the print dialog?">
				<cocoa key="ShowPrintDialog"/>
			</parameter>
		</command>

		<command name="quit" code="aevtquit" description="Quit the application.">
			<cocoa class="NSQuitCommand"/>
			<parameter name="saving" code="savo" type="save options" optional="yes" description="Should changes be saved before quitting?">
				<cocoa key="SaveOptions"/>
			</parameter>
		</command>

		<command name="count" code="corecnte" description="Return the number of elements of a particular class within an object.">
			<cocoa class="NSCountCommand"/>
			<access-group identifier="*"/>
			<direct-parameter type="specifier" requires-access="r" description="The objects to be counted."/>
			<parameter name="each" code="kocl" type="type" optional="yes" description="The class of objects to be counted." hidden="yes">
				<cocoa key="ObjectClass"/>
			</parameter>
			<result type="integer" description="The count."/>
		</command>

		<command name="delete" code="coredelo" description="Delete an object.">
			<cocoa class="NSDeleteCommand"/>
			<access-group identifier="*"/>
			<direct-parameter type="specifier" description="The object(s) to delete."/>
		</command>

		<command name="duplicate" code="coreclon" description="Copy an object.">
			<cocoa class="NSCloneCommand"/>
			<access-group identifier="*"/>
			<direct-parameter type="specifier" requires-access="r" description="The object(s) to copy."/>
			<parameter name="to" code="insh" type="location specifier" description="The location for the new copy or copies." optional="yes">
				<cocoa key="ToLocation"/>
			</parameter>
			<parameter name="with properties" code="prdt" type="record" description="Properties to set in the new copy or copies right away." optional="yes">
				<cocoa key="WithProperties"/>
			</parameter>
		</command>

		<command name="exists" code="coredoex" description="Verify that an object exists.">
			<cocoa class="NSExistsCommand"/>
			<access-group identifier="*"/>
			<direct-parameter type="any" requires-access="r" description="The object(s) to check."/>
			<result type="boolean" description="Did the object(s) exist?"/>
		</command>

		<command name="make" code="corecrel" description="Create a new object.">
			<cocoa class="NSCreateCommand"/>
			<access-group identifier="*"/>
			<parameter name="new" code="kocl" type="type" description="The class of the new object.">
				<cocoa key="ObjectClass"/>
			</parameter>
			<parameter name="at" code="insh" type="location specifier" optional="yes" description="The location at which to insert the object.">
				<cocoa key="Location"/>
			</parameter>
			<parameter name="with data" code="data" type="any" optional="yes" description="The initial contents of the object.">
				<cocoa key="ObjectData"/>
			</parameter>
			<parameter name="with properties" code="prdt" type="record" optional="yes" description="The initial values for properties of the object.">
				<cocoa key="KeyDictionary"/>
			</parameter>
			<result type="specifier" description="The new object."/>
		</command>

		<command name="move" code="coremove" description="Move an object to a new location.">
			<cocoa class="NSMoveCommand"/>
			<access-group identifier="*"/>
			<direct-parameter type="specifier" requires-access="r" description="The object(s) to move."/>
			<parameter name="to" code="insh" type="location specifier" description="The new location for the object(s).">
				<cocoa key="ToLocation"/>
			</parameter>
		</command>

		<class name="application" code="capp" description="The application's top-level scripting object.">
			<cocoa class="NSApplication"/>
			<property name="name" code="pnam" type="text" access="r" description="The name of the application."/>
			<property name="frontmost" code="pisf" type="boolean" access="r" description="Is this the active application?">
				<cocoa key="isActive"/>
			</property>
			<property name="version" code="vers" type="text" access="r" description="The version number of the application."/>
			<element type="document">
				<cocoa key="orderedDocuments"/>
			</element>
			<element type="window" access="r">
				<cocoa key="orderedWindows"/>
			</element>
			<responds-to command="open">
				<cocoa method="handleOpenScriptCommand:"/>
			</responds-to>
			<responds-to command="print">
				<cocoa method="handlePrintScriptCommand:"/>
			</responds-to>
			<responds-to command="quit">
				<cocoa method="handleQuitScriptCommand:"/>
			</responds-to>
		</class>

		<class name="document" code="docu" description="A document.">
			<cocoa class="NSDocument"/>
			<property name="name" code="pnam" type="text" access="r" description="Its name.">
				<cocoa key="displayName"/>
			</property>
			<property name="modified" code="imod" type="boolean" access="r" description="Has it been modified since the last save?">
				<cocoa key="isDocumentEdited"/>
			</property>
			<property name="file" code="file" type="file" access="r" description="Its location on disk, if it has one.">
				<cocoa key="fileURL"/>
			</property>
			<responds-to command="close">
				<cocoa method="handleCloseScriptCommand:"/>
			</responds-to>
			<responds-to command="print">
				<cocoa method="handlePrintScriptCommand:"/>
			</responds-to>
			<responds-to command="save">
				<cocoa method="handleSaveScriptCommand:"/>
			</responds-to>
		</class>

		<class name="window" code="cwin" description="A window.">
			<cocoa class="NSWindow"/>
			<property name="name" code="pnam" type="text" access="r" description="The title of the window.">
				<cocoa key="title"/>
			</property>
			<property name="id" code="ID  " type="integer" access="r" description="The unique identifier of the window.">
				<cocoa key="uniqueID"/>
			</property>
			<property name="index" code="pidx" type="integer" description="The index of the window, ordered front to back.">
				<cocoa key="orderedIndex"/>
			</property>
			<property name="bounds" code="pbnd" type="rectangle" description="The bounding rectangle of the window.">
				<cocoa key="boundsAsQDRect"/>
			</property>
			<property name="closeable" code="hclb" type="boolean" access="r" description="Does the window have a close button?">
				<cocoa key="hasCloseBox"/>
			</property>
			<property name="miniaturizable" code="ismn" type="boolean" access="r" description="Does the window have a minimize button?">
				<cocoa key="isMiniaturizable"/>
			</property>
			<property name="miniaturized" code="pmnd" type="boolean" description="Is the window minimized right now?">
				<cocoa key="isMiniaturized"/>
			</property>
			<property name="resizable" code="prsz" type="boolean" access="r" description="Can the window be resized?">
				<cocoa key="isResizable"/>
			</property>
			<property name="visible" code="pvis" type="boolean" description="Is the window visible right now?">
				<cocoa key="isVisible"/>
			</property>
			<property name="zoomable" code="iszm" type="boolean" access="r" description="Does the window have a zoom button?">
				<cocoa key="isZoomable"/>
			</property>
			<property name="zoomed" code="pzum" type="boolean" description="Is the window zoomed right now?">
				<cocoa key="isZoomed"/>
			</property>
			<property name="document" code="docu" type="document" access="r" description="The document whose contents are displayed in the window."/>
			<responds-to command="close">
				<cocoa method="handleCloseScriptCommand:"/>
			</responds-to>
			<responds-to command="print">
				<cocoa method="handlePrintScriptCommand:"/>
			</responds-to>
			<responds-to command="save">
				<cocoa method="handleSaveScriptCommand:"/>
			</responds-to>
		</class>

	</suite>

</dictionary>
"""##
}
