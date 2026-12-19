<?xml version="1.0" encoding="utf-8"?>
<!--
  Generates the schedule of an environment from the sample schedule.xml.

    Convert-CronSchedule -Path ./schedule.xml -Stylesheet ./environment.xslt `
        -Destination D:\ElektoCron\schedule.xml -Parameter @{ environment = 'prod'; logs = 'D:\ElektoCron\logs' }

  Shows the three most common uses: changing a value (the log directory), turning a job on or off per
  environment and removing the jobs marked for another environment. The mark is an attribute from a
  namespace of its own (env:only), which the schema accepts and the scheduler ignores.
-->
<xsl:stylesheet version="1.0"
                xmlns:xsl="http://www.w3.org/1999/XSL/Transform"
                xmlns:env="urn:elekto-cron:example:environment"
                exclude-result-prefixes="env">

  <xsl:output method="xml" indent="yes" encoding="utf-8" />

  <xsl:param name="environment" select="'prod'" />
  <xsl:param name="logs" select="'logs'" />

  <!-- Copies everything as is -->
  <xsl:template match="@* | node()">
    <xsl:copy>
      <xsl:apply-templates select="@* | node()" />
    </xsl:copy>
  </xsl:template>

  <!-- Log directory of the environment -->
  <xsl:template match="Settings/@logDirectory">
    <xsl:attribute name="logDirectory">
      <xsl:value-of select="$logs" />
    </xsl:attribute>
  </xsl:template>

  <!-- Jobs marked for an environment stay only in it (XSLT 1.0 does not take a variable in match) -->
  <xsl:template match="Job[@env:only]">
    <xsl:if test="@env:only = $environment">
      <xsl:copy>
        <xsl:apply-templates select="@* | node()" />
      </xsl:copy>
    </xsl:if>
  </xsl:template>

  <!-- Outside production, the maintenance is turned off -->
  <xsl:template match="Job[@id = 'maintenance']">
    <xsl:copy>
      <xsl:apply-templates select="@*[name() != 'enabled']" />
      <xsl:if test="$environment != 'prod'">
        <xsl:attribute name="enabled">false</xsl:attribute>
      </xsl:if>
    </xsl:copy>
  </xsl:template>

  <!-- The environment marks do not go to the generated file -->
  <xsl:template match="@env:*" />

</xsl:stylesheet>
