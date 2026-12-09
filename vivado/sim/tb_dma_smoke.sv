`timescale 1ns/1ps
// Actual synthesized AXI DMA and reset IP functional models, with a small AXI memory responder.
module tb_dma_smoke;
    reg clk=0;
    always #14 clk=~clk;
    reg external_reset_n=0;
    wire ic_reset_n, reset_n;
    design_1_rst_0 reset_ip (.slowest_sync_clk(clk), .ext_reset_in(external_reset_n),
        .aux_reset_in(1'b1), .mb_debug_sys_rst(1'b0), .dcm_locked(1'b1),
        .mb_reset(), .bus_struct_reset(), .peripheral_reset(),
        .interconnect_aresetn(ic_reset_n), .peripheral_aresetn(reset_n));

    reg awvalid=0, wvalid=0, bready=0, arvalid=0, rready=0;
    reg [9:0] awaddr=0, araddr=0;
    reg [31:0] wdata=0;
    wire awready,wready,bvalid,arready,rvalid;
    wire [1:0] bresp,rresp;
    wire [31:0] rdata;
    wire [31:0] mem_awaddr;
    wire [7:0] mem_awlen,mem_wstrb;
    wire [63:0] mem_wdata;
    wire mem_awvalid,mem_wvalid,mem_wlast,mem_bready;
    reg mem_bvalid=0;
    reg [31:0] stream_data=0;
    reg stream_valid=0,stream_last=0;
    wire stream_ready,irq;
    integer received_bytes=0, bursts=0;

`ifdef TEST_COST_DMA
    design_1_cost_dma_0 dma (
`else
    design_1_img_dma_0 dma (
`endif
        .s_axi_lite_aclk(clk), .m_axi_s2mm_aclk(clk), .axi_resetn(reset_n),
        .s_axi_lite_awvalid(awvalid), .s_axi_lite_awready(awready), .s_axi_lite_awaddr(awaddr),
        .s_axi_lite_wvalid(wvalid), .s_axi_lite_wready(wready), .s_axi_lite_wdata(wdata),
        .s_axi_lite_bresp(bresp), .s_axi_lite_bvalid(bvalid), .s_axi_lite_bready(bready),
        .s_axi_lite_arvalid(arvalid), .s_axi_lite_arready(arready), .s_axi_lite_araddr(araddr),
        .s_axi_lite_rvalid(rvalid), .s_axi_lite_rready(rready), .s_axi_lite_rdata(rdata), .s_axi_lite_rresp(rresp),
        .m_axi_s2mm_awaddr(mem_awaddr), .m_axi_s2mm_awlen(mem_awlen), .m_axi_s2mm_awsize(),
        .m_axi_s2mm_awburst(), .m_axi_s2mm_awprot(), .m_axi_s2mm_awcache(),
        .m_axi_s2mm_awvalid(mem_awvalid), .m_axi_s2mm_awready(1'b1),
        .m_axi_s2mm_wdata(mem_wdata), .m_axi_s2mm_wstrb(mem_wstrb), .m_axi_s2mm_wlast(mem_wlast),
        .m_axi_s2mm_wvalid(mem_wvalid), .m_axi_s2mm_wready(1'b1),
        .m_axi_s2mm_bresp(2'b00), .m_axi_s2mm_bvalid(mem_bvalid), .m_axi_s2mm_bready(mem_bready),
        .s2mm_prmry_reset_out_n(), .s_axis_s2mm_tdata(stream_data), .s_axis_s2mm_tkeep(4'hf),
        .s_axis_s2mm_tvalid(stream_valid), .s_axis_s2mm_tready(stream_ready),
        .s_axis_s2mm_tlast(stream_last), .s2mm_introut(irq), .axi_dma_tstvec()
    );
    always @(posedge clk) begin
        if (!reset_n) begin
            mem_bvalid <= 0;
            received_bytes <= 0;
            bursts <= 0;
        end else begin
            if (mem_awvalid) begin
                if (mem_awaddr !== 32'h1000) $fatal(1,"unexpected memory address %h",mem_awaddr);
                bursts <= bursts+1;
            end
            if (mem_bvalid && mem_bready) mem_bvalid <= 0;
            if (mem_wvalid) begin
                for (integer i=0;i<8;i=i+1) begin
                    if (mem_wstrb[i]) begin
                        if (mem_wdata[i*8 +: 8] !== (received_bytes+i))
                            $fatal(1,"data mismatch byte=%0d value=%h",received_bytes+i,mem_wdata[i*8 +: 8]);
                    end
                end
                received_bytes <= received_bytes + $countones(mem_wstrb);
                if (mem_wlast) mem_bvalid <= 1;
            end
        end
    end
    task automatic write_reg(input [9:0] addr,input [31:0] value);
        bit address_pending, data_pending;
        @(negedge clk);
        awaddr=addr; wdata=value;
        awvalid=1; wvalid=1;
        address_pending=1; data_pending=1;
        while (address_pending || data_pending) begin
            @(posedge clk);
            if (awvalid && awready) address_pending=0;
            if (wvalid && wready) data_pending=0;
            @(negedge clk);
            awvalid=address_pending; wvalid=data_pending;
        end
        bready=1;
        do @(posedge clk); while (!bvalid);
        if (bresp!==0) $fatal(1,"AXI write error %h",bresp);
        @(negedge clk); bready=0;
    endtask
    task automatic read_reg(input [9:0] addr,output [31:0] value);
        @(negedge clk); araddr=addr; arvalid=1;
        do @(posedge clk); while (!arready);
        @(negedge clk); arvalid=0; rready=1;
        do @(posedge clk); while (!rvalid);
        if (rresp!==0) $fatal(1,"AXI read error %h",rresp);
        value=rdata;
        @(negedge clk); rready=0;
    endtask
    reg [31:0] status,length;
    initial begin
        repeat(100) @(negedge clk);
        external_reset_n=1;
        wait(reset_n && ic_reset_n);
        repeat(100) @(negedge clk);
        write_reg('h30,32'h4);
        repeat(100) @(negedge clk);
        read_reg('h30,status);
        if(status[2]) $fatal(1,"DMA software reset stuck %h",status);
        write_reg('h30,32'h1001);
        write_reg('h48,32'h1000);
        write_reg('h58,16);
        for(integer beat=0;beat<4;beat=beat+1) begin
            @(negedge clk); stream_data={8'(beat*4+3),8'(beat*4+2),8'(beat*4+1),8'(beat*4)};
            stream_last=(beat==3); stream_valid=1;
            do @(posedge clk); while (!stream_ready);
            @(negedge clk); stream_valid=0;
        end
        wait(irq);
        read_reg('h34,status);
        read_reg('h58,length);
        if (!status[12] || status[14] || length!=16 || received_bytes!=16 || bursts!=1)
            $fatal(1,"DMA completion status=%h length=%0d bytes=%0d bursts=%0d",status,length,received_bytes,bursts);
        $display("TB_DMA_SMOKE_PASS bytes=%0d bursts=%0d status=%h length=%0d irq=%b",received_bytes,bursts,status,length,irq);
        $finish;
    end
    initial begin
        #1000000;
        $fatal(1,"DMA smoke test timed out");
    end
endmodule
